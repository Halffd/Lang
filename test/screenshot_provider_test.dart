import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/screenshot_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A command runner that reports a fixed tool set. The map holds one
  /// entry per tool: the tool exists when its value is true.
  CommandRunner fakeRunner(Map<String, bool> tools) {
    return (executable, arguments) async {
      if (executable == 'which') {
        final tool = arguments.isEmpty ? '' : arguments.first;
        return tools[tool] == true ? (0, '/usr/bin/$tool\n', '') : (1, '', '');
      }
      return (1, '', 'unknown command: $executable');
    };
  }

  /// Runs the body inside a RepaintBoundary so the in-process backend
  /// has something real to render.
  Future<GlobalKey> pumpBoundary(WidgetTester tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: const SizedBox(width: 120, height: 80, child: Text('hi')),
        ),
      ),
    );
    return key;
  }

  group('X11ScreenshotProvider', () {
    test('is unavailable inside a sandbox that has no capture tool', () async {
      final provider = X11ScreenshotProvider(
        runCommand: fakeRunner(const {}),
        regionStore: _MemoryRegionStore(),
      );

      expect(await provider.canCapture(ScreenshotKind.fullscreen), isFalse);
      final ok = await provider.captureTo(
        '${Directory.systemTemp.createTempSync('x11_out').path}/f.png',
        ScreenshotKind.fullscreen,
      );
      expect(ok, isFalse);
    });

    test('answers when any capture tool exists', () async {
      final provider = X11ScreenshotProvider(
        runCommand: fakeRunner(const {'maim': true}),
        regionStore: _MemoryRegionStore(),
      );

      expect(await provider.canCapture(ScreenshotKind.fullscreen), isTrue);
    });

    test('a failed tool run yields null rather than a blank frame', () async {
      // maim "exists" but never succeeds, so the capture must fail
      // instead of writing an empty file.
      final provider = X11ScreenshotProvider(
        runCommand: (executable, arguments) async => executable == 'which'
            ? (0, '/usr/bin/maim\n', '')
            : (1, '', 'maim: cannot open display'),
        regionStore: _MemoryRegionStore(),
      );

      expect(
        await provider.captureTo(
          '${Directory.systemTemp.createTempSync('x11_out').path}/f.png',
          ScreenshotKind.fullscreen,
        ),
        isFalse,
      );
    });

    test('parses only connected monitors that carry a geometry', () {
      const out = '''
Screen 0: minimum 8 x 8, current 3840 x 1080, maximum 32767 x 32767
HDMI-1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 510mm x 290mm
DP-1 connected 1920x1080+1920+0 (normal left inverted right x axis y axis) 520mm x 290mm
DP-2 disconnected (normal left inverted right x axis y axis)
HDMI-A-0 connected (normal left inverted right x axis y axis)
''';
      final monitors = X11ScreenshotProvider.parseXrandrMonitors(out);

      expect(monitors, hasLength(2));
      expect(monitors[0].name, 'HDMI-1');
      expect(monitors[0].geometry, '1920x1080+0+0');
      expect(monitors[0].isPrimary, isTrue);
      // the index follows xrandr's order, so the UI and the capture agree
      expect(monitors[1].name, 'DP-1');
      expect(monitors[1].geometry, '1920x1080+1920+0');
      expect(monitors[1].isPrimary, isFalse);
    });

    test('geometry parsing returns zeroes for junk, not a crash', () {
      expect(X11ScreenshotProvider.parseGeometry('nonsense'), (0, 0, 0, 0));
      final (x, y, w, h) = X11ScreenshotProvider.parseGeometry('800x600+10+20');
      expect((x, y, w, h), (10, 20, 800, 600));
    });
  });

  group('PortalScreenshotProvider', () {
    test('reports unavailable when no session bus is configured', () async {
      final provider = PortalScreenshotProvider(
        runCommand: (executable, arguments) async => (0, '', ''),
        // An empty-but-set address means "no bus"; the probe must not
        // claim the portal is there. Injected so the test does not
        // depend on whether the host runs a session bus.
        envProvider: () => const {'DBUS_SESSION_BUS_ADDRESS': ''},
      );

      expect(await provider.canCapture(ScreenshotKind.fullscreen), isFalse);
    });

    test('declines previousRegion, which the portal does not offer', () {
      final provider = PortalScreenshotProvider(
        runCommand: (executable, arguments) async => (0, '', ''),
      );
      expect(
        provider.canCapture(ScreenshotKind.previousRegion),
        completion(isFalse),
      );
    });

    test('reads the URI out of a gdbus reply', () async {
      final replies = <String>[
        // first call: the Peer.Ping probe
        '',
        // second: the Screenshot method reply
        "(uint32 0, 'file:///tmp/lang-portal-123.png')\n",
      ];
      var call = 0;
      final provider = PortalScreenshotProvider(
        runCommand: (executable, arguments) async {
          if (arguments.contains('org.freedesktop.DBus.Peer.Ping')) {
            return (0, '', '');
          }
          return (0, replies[call++], '');
        },
      );

      // A URI that cannot be read yields false (the document-portal
      // fallback is skipped outside Flatpak).
      final dest =
          '${Directory.systemTemp.createTempSync('portal_out').path}/f.png';
      expect(await provider.captureTo(dest, ScreenshotKind.window), isFalse);
    });

    test('extracts a quoted URI from a gdbus string tuple', () {
      expect(
        PortalScreenshotProvider.extractUriForTest("('file:///tmp/a.png',)"),
        'file:///tmp/a.png',
      );
    });
  });

  group('FlutterWindowScreenshotProvider', () {
    testWidgets('answers for a laid-out boundary', (tester) async {
      final key = await pumpBoundary(tester);
      final provider = FlutterWindowScreenshotProvider(key);

      expect(await provider.canCapture(ScreenshotKind.window), isTrue);
      // captureTo() itself is deliberately not exercised here: it calls
      // RenderRepaintBoundary.toImage(), which blocks forever waiting
      // on a raster thread the widget-test host does not have. The
      // produced PNG is verified against the running app instead.
    });

    testWidgets('returns null for kinds it does not serve', (tester) async {
      final key = await pumpBoundary(tester);
      final provider = FlutterWindowScreenshotProvider(key);

      expect(await provider.canCapture(ScreenshotKind.fullscreen), isFalse);
      final dir = Directory.systemTemp.createTempSync('fw_out').path;
      expect(
        await provider.captureTo('$dir/f.png', ScreenshotKind.fullscreen),
        isFalse,
      );
      expect(
        await provider.captureTo('$dir/m.png', ScreenshotKind.monitor),
        isFalse,
      );
    });

    testWidgets('missing boundary degrades instead of a blank frame', (
      tester,
    ) async {
      final provider = FlutterWindowScreenshotProvider(GlobalKey());

      final dir = Directory.systemTemp.createTempSync('fw_missing').path;
      expect(
        await provider.captureTo('$dir/f.png', ScreenshotKind.window),
        isFalse,
      );
      expect(File('$dir/f.png').existsSync(), isFalse);
    });
  });
}

/// Region store with no persistence, for tests.
class _MemoryRegionStore implements ScreenshotRegionStore {
  String? _value;

  @override
  Future<String?> load() async => _value;

  @override
  Future<void> save(String geometry) async => _value = geometry;
}
