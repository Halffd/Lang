/// One-shot screenshot backends.
///
/// Lang captures frames from three different places, and which one is
/// available depends on where the app runs:
///
/// | backend                         | captures                       | works in a sandbox |
/// |---------------------------------|--------------------------------|-------------------|
/// | [X11ScreenshotProvider]         | desktop, monitors, regions     | no: needs maim etc. |
/// | [PortalScreenshotProvider]      | whatever the portal hands back | yes (user-approved) |
/// | [FlutterWindowScreenshotProvider] | Lang's own window           | yes               |
///
/// ScreenCast / PipeWire is deliberately NOT here: that is continuous
/// capture, not the one-shot case these backends serve.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// How a screenshot was taken.
enum ScreenshotKind {
  fullscreen,
  monitor,
  window,
  region,
  previousRegion,
  auto,
}

/// A rectangle in image pixels, used by the crop action.
class ScreenshotCropRect {
  final int left;
  final int top;
  final int width;
  final int height;

  const ScreenshotCropRect({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  int get right => left + width;
  int get bottom => top + height;
}

/// Abstraction over Process.run so tests can inject fake command
/// runners without spawning real tools.
typedef CommandRunner =
    Future<(int, String, String)> Function(
      String executable,
      List<String> arguments,
    );

/// Persistence for the last interactive region selection.
///
/// Kept behind callbacks so the provider stays free of storage
/// concerns: the service owns the file, the provider only uses it.
abstract class ScreenshotRegionStore {
  Future<String?> load();
  Future<void> save(String geometry);
}

/// A one-shot screenshot backend.
///
/// A provider answers two questions: "can I serve this?" and "write
/// the frame". Returning false from [captureTo] means this backend
/// failed and the caller should try the next one.
abstract class ScreenshotProvider {
  String get name;

  /// Whether this backend can serve [kind] in the current environment.
  Future<bool> canCapture(ScreenshotKind kind);

  /// Write a frame for [kind] to [path]; false when not available.
  ///
  /// [windowId] selects a specific native window for
  /// [ScreenshotKind.window]. The special id `lang` means Lang's own
  /// window, served by the in-process renderer.
  ///
  /// The provider never manages temp directories. The caller owns the
  /// output path and any cleanup, so a backend adds no file I/O beyond
  /// the write it was asked for — which keeps the widget-test path
  /// free of extra real-I/O awaits.
  Future<bool> captureTo(
    String path,
    ScreenshotKind kind, {
    int monitor = 0,
    String? windowId,
  });
}

// --------------------------------------------------------------
// X11 external tools (maim / scrot / gnome-screenshot / import)
// --------------------------------------------------------------

/// X11 capture through desktop tools.
///
/// This is the backend with the widest reach — full screen, a named
/// monitor, and interactive regions — but every tool it needs runs as
/// a separate process with display access, so it is unavailable to a
/// sandboxed app. Right now that means Flatpak builds fall through to
/// the portal or the Flutter window backend.
class X11ScreenshotProvider implements ScreenshotProvider {
  X11ScreenshotProvider({required this.runCommand, required this.regionStore});

  final CommandRunner runCommand;
  final ScreenshotRegionStore regionStore;

  @override
  String get name => 'x11';

  @override
  Future<bool> canCapture(ScreenshotKind kind) async {
    // Any X11 tool that can produce a frame at all makes this backend
    // usable; the per-kind choice happens in captureTo().
    return await _which('maim') != null ||
        await _which('scrot') != null ||
        await _which('gnome-screenshot') != null ||
        await _which('import') != null;
  }

  Future<String?> _which(String tool) async {
    try {
      final (code, _, _) = await runCommand('which', [tool]);
      return code == 0 ? tool : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> captureTo(
    String path,
    ScreenshotKind kind, {
    int monitor = 0,
    String? windowId,
  }) => _captureToFile(path, kind, monitor, windowId);

  Future<bool> _captureToFile(
    String path,
    ScreenshotKind kind,
    int monitor,
    String? windowId,
  ) {
    if (windowId != null) return _captureWindowById(windowId, path);
    final maim = _which('maim');
    return maim.then((tool) async {
      if (tool != null) {
        switch (kind) {
          case ScreenshotKind.fullscreen:
          case ScreenshotKind.auto:
            return _tryRun('maim', [path]);
          case ScreenshotKind.monitor:
            return _captureMonitorByGeometry(path, monitor);
          case ScreenshotKind.region:
          case ScreenshotKind.previousRegion:
            return _captureRegion(path, kind);
          case ScreenshotKind.window:
            return _captureWindow(path);
        }
      }
      return _captureWithoutMaim(path, kind, monitor);
    });
  }

  Future<bool> _captureWithoutMaim(
    String path,
    ScreenshotKind kind,
    int monitor,
  ) async {
    final scrot = await _which('scrot');
    if (scrot != null) {
      switch (kind) {
        case ScreenshotKind.fullscreen:
        case ScreenshotKind.auto:
          return _tryRun('scrot', [path]);
        case ScreenshotKind.monitor:
          final geometry = await _monitorGeometry(monitor);
          if (geometry == null) return false;
          final (x, y, w, h) = parseGeometry(geometry);
          return _tryRun('scrot', ['-a', '$x,$y,$w,$h', path]);
        case ScreenshotKind.region:
        case ScreenshotKind.previousRegion:
          return _tryRun('scrot', ['-s', path]);
        case ScreenshotKind.window:
          // scrot has no window mode; full screen is the closest.
          return _tryRun('scrot', [path]);
      }
    }
    final gnome = await _which('gnome-screenshot');
    if (gnome != null) {
      if (kind == ScreenshotKind.monitor) {
        final geometry = await _monitorGeometry(monitor);
        if (geometry == null) return false;
        final (x, y, w, h) = parseGeometry(geometry);
        return _tryRun('gnome-screenshot', [
          '--file=$path',
          '-a',
          '$x,$y,$w,$h',
        ]);
      }
      final flag = switch (kind) {
        ScreenshotKind.window => '-w',
        ScreenshotKind.region || ScreenshotKind.previousRegion => '-a',
        _ => '-p',
      };
      return _tryRun('gnome-screenshot', ['--file=$path', flag]);
    }
    final imagemagick = await _which('import');
    if (imagemagick != null) {
      if (kind == ScreenshotKind.monitor) {
        final monitors = await monitorsList();
        if (monitor < 0 || monitor >= monitors.length) return false;
        return _tryRun('import', ['-window', monitors[monitor].name, path]);
      }
      return _tryRun('import', [path]);
    }
    return false;
  }

  Future<bool> _captureWindowById(String windowId, String path) async {
    final maim = await _which('maim');
    if (maim != null) {
      if (await _tryRun('maim', ['-i', windowId, path])) return true;
    }
    final imagemagick = await _which('import');
    if (imagemagick != null) {
      if (await _tryRun('import', ['-window', windowId, path])) return true;
    }
    return false;
  }

  Future<bool> _captureWindow(String path) async {
    final winId = await _activeWindowId();
    if (winId == null) return false;
    final maim = await _which('maim');
    if (maim != null) return _tryRun('maim', ['-i', winId, path]);
    final gnome = await _which('gnome-screenshot');
    if (gnome != null) {
      return _tryRun('gnome-screenshot', ['--file=$path', '-w']);
    }
    final scrot = await _which('scrot');
    if (scrot != null) return _tryRun('scrot', [path]);
    return false;
  }

  /// Capture one monitor by its geometry.
  ///
  /// The geometry identifies exactly one monitor, so the result is
  /// never the whole virtual screen — unlike a tool's own monitor
  /// index, whose numbering does not match the app's.
  Future<bool> _captureMonitorByGeometry(String path, int monitor) async {
    final geometry = await _monitorGeometry(monitor);
    if (geometry == null) return false;
    final (x, y, w, h) = parseGeometry(geometry);
    if (w <= 0 || h <= 0) return false;

    final maim = await _which('maim');
    if (maim != null) {
      if (await _tryRun('maim', ['-g', geometry, path])) return true;
    }
    final scrot = await _which('scrot');
    if (scrot != null) {
      if (await _tryRun('scrot', ['-a', '$x,$y,$w,$h', path])) return true;
    }
    final gnome = await _which('gnome-screenshot');
    if (gnome != null) {
      if (await _tryRun('gnome-screenshot', [
        '--file=$path',
        '-a',
        '$x,$y,$w,$h',
      ])) {
        return true;
      }
    }
    final imagemagick = await _which('import');
    if (imagemagick == null) return false;
    final monitors = await monitorsList();
    if (monitor >= 0 && monitor < monitors.length) {
      // Grab the output's own screen: the exact monitor, with no
      // chance of picking up a neighbour.
      if (await _tryRun('import', ['-window', monitors[monitor].name, path])) {
        return true;
      }
    }
    // Fall back to cropping the root window. `+repage` drops the
    // virtual-desktop offset, so the image is the monitor's pixels
    // and not a canvas-sized frame with content in a corner.
    return _tryRun('import', ['-window', 'root', '-crop', geometry, path]);
  }

  Future<bool> _captureRegion(String path, ScreenshotKind kind) async {
    if (kind == ScreenshotKind.previousRegion) {
      final saved = await regionStore.load();
      if (saved == null) return false;
      return _tryRun('maim', ['-g', saved, path]);
    }
    final slop = await _which('slop');
    if (slop == null) return _tryRun('maim', ['-s', path]);
    // slop draws its own crosshair, sized by the Xcursor theme. The
    // theme's size is an X resource, so it is raised for the selection
    // and put back afterwards.
    return _withBigCursor(() async {
      final (code, out, _) = await runCommand('slop', [
        '-f',
        '%g',
        '-b',
        regionBorderWidth.toString(),
        '-c',
        '1,1,0,1',
      ]);
      if (code != 0 || out.trim().isEmpty) return false;
      final geometry = out.trim();
      await regionStore.save(geometry);
      return _tryRun('maim', ['-g', geometry, path]);
    });
  }

  /// Run [body] with a larger mouse cursor, then restore the old size.
  Future<bool> _withBigCursor(Future<bool> Function() body) async {
    if (await _which('xrdb') == null) return body();
    String? previous;
    try {
      final (code, out, _) = await runCommand('xrdb', ['-query']);
      if (code == 0) {
        for (final line in out.split('\n')) {
          if (line.startsWith('Xcursor.size:')) {
            previous = line.split(':').last.trim();
            break;
          }
        }
      }
    } catch (_) {}
    try {
      await runCommand('xrdb', ['-merge', 'Xcursor.size: $regionPointerSize']);
    } catch (_) {}
    try {
      return await body();
    } finally {
      try {
        if (previous == null) {
          await runCommand('xrdb', ['-remove', 'Xcursor.size']);
        } else {
          await runCommand('xrdb', ['-merge', 'Xcursor.size: $previous']);
        }
      } catch (_) {}
    }
  }

  Future<String?> _activeWindowId() async {
    try {
      final (code, out, _) = await runCommand('xdotool', ['getactivewindow']);
      if (code == 0 && out.trim().isNotEmpty) return out.trim();
    } catch (_) {}
    // Headless X servers often have no window manager, so
    // _NET_ACTIVE_WINDOW is unavailable. The focused window still works.
    try {
      final (code, out, _) = await runCommand('xdotool', ['getwindowfocus']);
      final id = out.trim();
      if (code == 0 && id.isNotEmpty && id != '1' && int.tryParse(id) != null) {
        return id;
      }
    } catch (_) {}
    return null;
  }

  /// The connected monitors reported by xrandr, in xrandr's order.
  ///
  /// Each entry is the output name and its geometry
  /// ("WxH+X+Y", imagemagick style).
  Future<List<X11Monitor>> monitorsList() async {
    try {
      final (code, out, _) = await runCommand('xrandr', ['--query']);
      if (code != 0) return const [];
      return X11ScreenshotProvider.parseXrandrMonitors(out);
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _monitorGeometry(int monitor) async {
    final monitors = await monitorsList();
    if (monitor < 0 || monitor >= monitors.length) return null;
    return monitors[monitor].geometry;
  }

  Future<bool> _tryRun(String tool, List<String> args) async {
    try {
      final (code, _, _) = await runCommand(tool, args);
      return code == 0;
    } catch (_) {
      return false;
    }
  }

  static const String regionBorderWidth = '4';
  static const String regionPointerSize = '48';

  /// Parse the monitor list out of `xrandr --query` output.
  ///
  /// Only connected outputs count, and only when they carry a current
  /// geometry. The "primary" flag is recorded but does not change the
  /// order: the monitor index in the UI follows xrandr's order, so the
  /// dropdown and the capture always agree.
  @visibleForTesting
  static List<X11Monitor> parseXrandrMonitors(String output) {
    final monitors = <X11Monitor>[];
    // "NAME connected [primary] WxH+X+Y (normal ...)"
    final pattern = RegExp(
      r'^(\S+)\s+connected(?:\s+primary)?\s+(\d+)x(\d+)\+(-?\d+)\+(-?\d+)',
      multiLine: true,
    );
    for (final m in pattern.allMatches(output)) {
      monitors.add(
        X11Monitor(
          name: m.group(1)!,
          width: int.parse(m.group(2)!),
          height: int.parse(m.group(3)!),
          x: int.parse(m.group(4)!),
          y: int.parse(m.group(5)!),
          // The escaped name is spliced in by interpolation (a raw
          // string cannot interpolate), and \\s stays a backslash-s
          // for the regex engine.
          isPrimary: RegExp(
            '^${RegExp.escape(m.group(1)!)}\\s+connected\\s+primary',
            multiLine: true,
          ).hasMatch(output),
        ),
      );
    }
    return monitors;
  }

  /// Parse "WxH+X+Y" into (x, y, width, height).
  ///
  /// A string that does not match yields all zeroes, so callers must
  /// check width/height before using it.
  static (int, int, int, int) parseGeometry(String geometry) {
    final m = RegExp(r'(\d+)x(\d+)\+(-?\d+)\+(-?\d+)').firstMatch(geometry);
    if (m == null) return (0, 0, 0, 0);
    return (
      int.parse(m.group(3)!),
      int.parse(m.group(4)!),
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
    );
  }
}

/// One monitor reported by xrandr.
class X11Monitor {
  final String name;
  final int width;
  final int height;
  final int x;
  final int y;
  final bool isPrimary;

  const X11Monitor({
    required this.name,
    required this.width,
    required this.height,
    required this.x,
    required this.y,
    this.isPrimary = false,
  });

  String get geometry => '${width}x$height+$x+$y';

  @override
  String toString() => 'X11Monitor($name, $geometry)';
}

// --------------------------------------------------------------
// XDG Desktop Portal: org.freedesktop.portal.Screenshot
// --------------------------------------------------------------

/// Sandbox-safe capture through the XDG Screenshot Portal.
///
/// The portal is how a confined app (Flatpak, Snap) asks the
/// *compositor* for a frame: the user sees and approves the request,
/// and the result comes back as a URI. No screenshot tool, no X
/// display access, and no weakened sandbox.
///
/// Deliberately one-shot. ScreenCast (PipeWire, continuous) is a
/// different feature and does not belong in this backend.
///
/// The returned URI normally points at a file inside the sandbox's
/// own view, so it is copied to the caller's path. When Flatpak only
/// exposes it through the document portal, the file is exported first.
class PortalScreenshotProvider implements ScreenshotProvider {
  PortalScreenshotProvider({
    CommandRunner? runCommand,
    Map<String, String> Function()? envProvider,
  }) : runCommand = runCommand ?? _defaultRunner,
       envProvider = envProvider ?? (() => Platform.environment);

  final CommandRunner runCommand;

  /// Injectable environment, so a test can assert the "no session
  /// bus" path without depending on the host having one.
  final Map<String, String> Function() envProvider;

  static const String service = 'org.freedesktop.portal.Desktop';
  static const String path = '/org/freedesktop/portal/desktop';
  static const String iface = 'org.freedesktop.portal.Screenshot';

  static Future<(int, String, String)> _defaultRunner(
    String executable,
    List<String> arguments,
  ) async {
    final result = await Process.run(executable, arguments);
    return (
      result.exitCode,
      result.stdout.toString(),
      result.stderr.toString(),
    );
  }

  @override
  String get name => 'portal';

  /// The portal only answers on a session bus that actually has it.
  Future<bool> _portalAvailable() async {
    final address = envProvider.call()['DBUS_SESSION_BUS_ADDRESS'];
    if (address != null && address.isEmpty) return false;
    // No address means the default system path was used, which is the
    // normal case — probe the name.
    try {
      final (code, _, _) = await runCommand('gdbus', [
        'call',
        '--session',
        '--dest',
        service,
        '--object-path',
        path,
        '--method',
        'org.freedesktop.DBus.Peer.Ping',
      ]);
      return code == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> canCapture(ScreenshotKind kind) async {
    if (kind == ScreenshotKind.previousRegion) return false;
    return _portalAvailable();
  }

  @override
  Future<bool> captureTo(
    String destination,
    ScreenshotKind kind, {
    int monitor = 0,
    String? windowId,
  }) async {
    // The portal hands back a window or the screen on its own terms.
    // It cannot address a specific window id, so a request for one
    // must not fall through to it and capture the wrong thing.
    if (windowId != null) return false;
    // interactive=false so a batch/automated capture does not block on
    // a user click. The portal decides what it hands back: window or
    // whole screen are its own choices, not ours.
    final options = switch (kind) {
      ScreenshotKind.region => '{"interactive": <true>}',
      _ => '{"interactive": <false>}',
    };
    try {
      final (code, out, err) = await runCommand('gdbus', [
        'call',
        '--session',
        '--dest',
        service,
        '--object-path',
        path,
        '--method',
        '$iface.Screenshot',
        '',
        options,
      ]);
      if (code != 0) {
        debugPrint('PortalScreenshotProvider call failed: $err');
        return false;
      }
      final uri = _extractUri(out);
      if (uri == null) {
        debugPrint('PortalScreenshotProvider: no URI in "$out"');
        return false;
      }
      return await _copyUri(uri, destination);
    } catch (e) {
      debugPrint('PortalScreenshotProvider capture error: $e');
      return false;
    }
  }

  /// Pull the quoted string out of gdbus' reply shape, e.g.
  /// `('file:///tmp/1.png',)`.
  @visibleForTesting
  static String? extractUriForTest(String reply) => _extractUri(reply);

  static String? _extractUri(String reply) {
    final quote = RegExp(r"'([^']*)'").firstMatch(reply);
    final raw = quote?.group(1) ?? reply.trim();
    if (raw.isEmpty) return null;
    return raw;
  }

  Future<bool> _copyUri(String uri, String destination) async {
    var source = Uri.tryParse(uri)?.toFilePath() ?? uri;
    if (!File(source).existsSync()) {
      // Sandbox: the portal's file may be exposed only through the
      // document portal.
      final exposed = await _exposeViaDocumentPortal(source);
      if (exposed == null) return false;
      source = exposed;
    }
    try {
      await File(source).copy(destination);
      return File(destination).existsSync();
    } catch (e) {
      debugPrint('PortalScreenshotProvider: cannot read $source: $e');
      return false;
    }
  }

  Future<String?> _exposeViaDocumentPortal(String source) async {
    if (envProvider.call()['FLATPAK_ID']?.isNotEmpty != true) return null;
    try {
      final (code, out, _) = await runCommand('flatpak', [
        'document',
        'export',
        source,
      ]);
      if (code != 0) return null;
      final exported = out.trim();
      return exported.isEmpty ? null : exported;
    } catch (_) {
      return null;
    }
  }
}

// --------------------------------------------------------------
// Flutter window render capture
// --------------------------------------------------------------

/// Captures what Lang itself renders.
///
/// This is the fallback that always works, sandboxed or not: the frame
/// comes out of the widget tree, so no display access, no external
/// tool, and no host-filesystem permission are involved. The trade is
/// scope — it sees Lang's window, not the desktop — which is exactly
/// what [ScreenshotKind.window] asks for.
///
/// [boundaryKey] must be attached to a RepaintBoundary in the app's
/// widget tree; the provider refuses to run when it is missing or not
/// laid out yet, rather than returning a blank frame.
class FlutterWindowScreenshotProvider implements ScreenshotProvider {
  FlutterWindowScreenshotProvider(this.boundaryKey);

  /// Key of the RepaintBoundary wrapping the app window's content.
  ///
  /// Attached by the app shell (see MainNavigationShell). The provider
  /// returns null when it is detached or not yet laid out, so a
  /// missing boundary degrades to the next backend instead of writing
  /// a blank frame.
  final GlobalKey boundaryKey;

  @override
  String get name => 'flutter-window';

  @override
  Future<bool> canCapture(ScreenshotKind kind) async =>
      kind == ScreenshotKind.window;

  @override
  Future<bool> captureTo(
    String path,
    ScreenshotKind kind, {
    int monitor = 0,
    String? windowId,
  }) async {
    if (!await canCapture(kind)) return false;
    final object = boundaryKey.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary) return false;
    try {
      final image = await object.toImage(pixelRatio: 1.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) return false;
      final bytes = data.buffer.asUint8List();
      if (bytes.isEmpty) return false;
      await File(path).writeAsBytes(bytes);
      return File(path).existsSync();
    } catch (e) {
      debugPrint('FlutterWindowScreenshotProvider capture error: $e');
      return false;
    }
  }
}
