import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lang/core/services/screenshot_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ScreenshotService service;
  late List<(String, List<String>)> commands;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('screenshot_test');
    commands = [];
    service = ScreenshotService();
    service.dirProvider = () async => tempDir;
    // Real detection reads DISPLAY/WAYLAND_DISPLAY from the process env,
    // which is unset on headless CI, so capture would bail out as
    // unsupported before ever reaching the fakes below. The dedicated
    // detectPlatform test clears this to exercise the real probe.
    service.platformOverride = () async => ScreenshotPlatform.x11;
    service.runCommand = (executable, arguments) async {
      commands.add((executable, arguments));
      // fake environment:
      // - which: maim/slop/xdotool/xrandr exist, nothing else
      // - maim "writes" the output file
      if (executable == 'which') {
        const tools = {'maim', 'slop', 'xdotool', 'xrandr'};
        return (tools.contains(arguments.first) ? 0 : 1, '', '');
      }
      if (executable == 'xrandr') {
        const out = '''
HDMI-1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 527mm x 296mm
DP-1 connected 1280x1024+1920+0 (normal left inverted right x axis y axis) 338mm x 270mm
HDMI-0 disconnected (normal left inverted right x axis y axis)
''';
        return (0, out, '');
      }
      if (executable == 'xdotool') {
        return (0, '1234567', '');
      }
      if (executable == 'slop') {
        return (0, '640x480+100+200', '');
      }
      if (executable == 'maim') {
        // simulate writing the capture file
        final path = arguments.last;
        File(
          path,
        ).writeAsBytesSync(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]));
        return (0, '', '');
      }
      return (1, '', 'not found');
    };
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('capture fullscreen uses maim and registers item', () async {
    final item = await service.capture(ScreenshotKind.fullscreen);

    expect(item, isNotNull);
    expect(item!.kind, ScreenshotKind.fullscreen);
    expect(File(item.path).existsSync(), isTrue);
    expect(service.items, hasLength(1));

    // maim was invoked with just the path
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    expect(maimCalls, isNotEmpty);
    expect(maimCalls.last, hasLength(1));
    expect(maimCalls.last.single, endsWith('.png'));
  });

  test('capture window passes xdotool window id to maim', () async {
    final item = await service.capture(ScreenshotKind.window);

    expect(item, isNotNull);
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    expect(maimCalls.any((args) => args.contains('1234567')), isTrue);
  });

  test('capture window uses the chosen window id', () async {
    final item = await service.capture(
      ScreenshotKind.window,
      windowId: '0x03a00007',
    );

    expect(item, isNotNull);
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    expect(
      maimCalls.any(
        (args) => args.contains('-i') && args.contains('0x03a00007'),
      ),
      isTrue,
    );
  });

  test('windows lists names, classes and previews', () async {
    service.runCommand = (executable, arguments) async {
      commands.add((executable, arguments));
      if (executable == 'wmctrl' && arguments.first == '-lx') {
        return (
          0,
          '0x03a00007  0 Navigator.Firefox  host  Docs\n'
              '0x04a00001  0 lang.Lang          host  Lang',
          '',
        );
      }
      if (executable == 'which') {
        return (arguments.first == 'maim' ? 0 : 1, '', '');
      }
      if (executable == 'maim') {
        File(
          arguments.last,
        ).writeAsBytesSync(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]));
        return (0, '', '');
      }
      return (1, '', '');
    };

    final windows = await service.windows();

    // Lang's own window is always offered, plus every enumerated one.
    expect(windows.length, 3);
    expect(windows.first.id, ScreenshotWindow.langId);
    final docs = windows.firstWhere((w) => w.title == 'Docs');
    expect(docs.id, '0x03a00007');
    expect(docs.appClass, 'Navigator.Firefox');
    expect(docs.preview, isNotNull);
    final lang = windows.firstWhere((w) => w.id == '0x04a00001');
    expect(lang.title, 'Lang');
    expect(lang.appClass, 'lang.Lang');
    expect(lang.preview, isNotNull);
  });

  test('capture region saves geometry and previous region reuses it', () async {
    final region = await service.capture(ScreenshotKind.region);
    expect(region, isNotNull);

    // slop was asked for geometry
    expect(commands.any((c) => c.$1 == 'slop' && c.$2.contains('%g')), isTrue);
    // geometry saved for next time
    expect(await service.lastRegionGeometryForTest(), '640x480+100+200');

    final prev = await service.capture(ScreenshotKind.previousRegion);
    expect(prev, isNotNull);
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    // previous region runs maim -g <geometry> <path>
    expect(
      maimCalls.any(
        (args) => args.contains('-g') && args.contains('640x480+100+200'),
      ),
      isTrue,
    );
  });

  test('previous region fails when no region was saved', () async {
    final item = await service.capture(ScreenshotKind.previousRegion);
    expect(item, isNull);
    expect(service.items, isEmpty);
  });

  test('monitor capture uses the monitor geometry, not a bare index', () async {
    final item = await service.capture(ScreenshotKind.monitor, monitor: 0);
    expect(item, isNotNull);
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    // maim's -m index is 1-based and its order does not match
    // xrandr's, so the capture must go by the monitor's geometry.
    expect(maimCalls.any((args) => args.contains('-m')), isFalse);
    expect(
      maimCalls.any(
        (args) => args.contains('-g') && args.contains('1920x1080+0+0'),
      ),
      isTrue,
    );
  });

  test(
    'a monitor capture never falls back to the whole virtual screen',
    () async {
      // the second monitor starts at x=1920, so a capture that ignores
      // the geometry would be the whole desktop
      final item = await service.capture(ScreenshotKind.monitor, monitor: 1);
      expect(item, isNotNull);
      final maimCalls = commands
          .where((c) => c.$1 == 'maim')
          .map((c) => c.$2)
          .toList();
      expect(
        maimCalls.any(
          (args) => args.contains('-g') && args.contains('1280x1024+1920+0'),
        ),
        isTrue,
      );
      // no call may capture the root window
      expect(maimCalls.any((args) => args.contains('root')), isFalse);
    },
  );

  test('auto capture uses saved region when available', () async {
    await service.capture(ScreenshotKind.region); // establish region
    final before = service.items.length;
    final item = await service.capture(ScreenshotKind.auto);
    expect(item, isNotNull);
    expect(service.items.length, before + 1);
    final maimCalls = commands
        .where((c) => c.$1 == 'maim')
        .map((c) => c.$2)
        .toList();
    expect(
      maimCalls.any(
        (args) => args.contains('-g') && args.contains('640x480+100+200'),
      ),
      isTrue,
    );
  });

  test('captureWithPipeline runs ocr and copies when enabled', () async {
    String? copiedText;
    String? ocrInputPath;
    final item = await service.captureWithPipeline(
      ScreenshotKind.fullscreen,
      autoOcr: true,
      copyOcrText: true,
      copyImage: false,
      ocrRunner: (path) async {
        ocrInputPath = path;
        return 'recognized text';
      },
      copyTextRunner: (text) async {
        copiedText = text;
      },
    );

    expect(item, isNotNull);
    expect(ocrInputPath, item!.path);
    expect(item.ocrText, 'recognized text');
    expect(copiedText, 'recognized text');
    // registry holds the OCR text too
    expect(
      service.items.firstWhere((i) => i.id == item.id).ocrText,
      'recognized text',
    );
  });

  test('captureWithPipeline without autoOcr leaves ocrText null', () async {
    final item = await service.captureWithPipeline(
      ScreenshotKind.fullscreen,
      autoOcr: false,
      copyOcrText: true,
      copyImage: false,
      ocrRunner: (path) async => 'should not run',
      copyTextRunner: (text) async {
        fail('copy should not run without ocr text');
      },
    );

    expect(item, isNotNull);
    expect(item!.ocrText, isNull);
  });

  test('autoTranslate replaces ocr text with the translation', () async {
    String? translatedInput;
    String? copiedText;
    final item = await service.captureWithPipeline(
      ScreenshotKind.fullscreen,
      autoOcr: true,
      copyOcrText: true,
      copyImage: false,
      autoTranslate: true,
      ocrRunner: (path) async => 'raw text',
      translateRunner: (text) async {
        translatedInput = text;
        return 'translated text';
      },
      copyTextRunner: (text) async {
        copiedText = text;
      },
    );

    expect(translatedInput, 'raw text');
    expect(item!.ocrText, 'translated text');
    expect(copiedText, 'translated text');
    expect(
      service.items.firstWhere((i) => i.id == item.id).ocrText,
      'translated text',
    );
  });

  test('autoTranslate off leaves ocr text untouched', () async {
    final item = await service.captureWithPipeline(
      ScreenshotKind.fullscreen,
      autoOcr: true,
      copyOcrText: false,
      copyImage: false,
      ocrRunner: (path) async => 'raw text',
      translateRunner: (text) async => fail('should not translate'),
    );

    expect(item!.ocrText, 'raw text');
  });

  test('a failed or empty translation keeps the original ocr text', () async {
    for (final response in <String?>[null, '   ']) {
      final item = await service.captureWithPipeline(
        ScreenshotKind.fullscreen,
        autoOcr: true,
        copyOcrText: false,
        copyImage: false,
        autoTranslate: true,
        ocrRunner: (path) async => 'raw text',
        translateRunner: (text) async => response,
      );

      expect(item!.ocrText, 'raw text');
    }
  });

  test('items roundtrip through json', () async {
    final item = await service.capture(ScreenshotKind.window);
    expect(item, isNotNull);
    final json = item!.toJson();
    final restored = ScreenshotItem.fromJson(json);
    expect(restored.id, item.id);
    expect(restored.path, item.path);
    expect(restored.kind, ScreenshotKind.window);
    expect(restored.timestamp, item.timestamp);
  });

  test('remove deletes file and registry entry', () async {
    final item = await service.capture(ScreenshotKind.fullscreen);
    expect(item, isNotNull);
    final path = item!.path;
    expect(File(path).existsSync(), isTrue);

    service.remove(item.id);
    expect(service.items, isEmpty);
    expect(File(path).existsSync(), isFalse);
  });

  test('clear removes everything', () async {
    await service.capture(ScreenshotKind.fullscreen);
    await service.capture(ScreenshotKind.window);
    expect(service.items.length, 2);

    service.clear();
    expect(service.items, isEmpty);
    expect(
      tempDir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.png'),
      ),
      isEmpty,
    );
  });

  test('setOcrText updates stored item', () async {
    final item = await service.capture(ScreenshotKind.fullscreen);
    service.setOcrText(item!.id, 'hello');
    expect(service.items.first.ocrText, 'hello');
  });

  test(
    'detectPlatform probes the real environment when not overridden',
    () async {
      // Clear the override so this exercises the real DISPLAY/WAYLAND_DISPLAY
      // probe. The result depends on the host, so assert only that it is a
      // known backend and that a headless host reports unsupported.
      service.platformOverride = null;
      final platform = await service.detectPlatform();

      expect(
        platform,
        anyOf(
          ScreenshotPlatform.x11,
          ScreenshotPlatform.wayland,
          ScreenshotPlatform.windows,
          ScreenshotPlatform.macos,
          ScreenshotPlatform.unsupported,
        ),
      );
      final hasDisplay =
          Platform.environment['DISPLAY'] != null ||
          Platform.environment['WAYLAND_DISPLAY'] != null;
      if (!hasDisplay) {
        expect(platform, ScreenshotPlatform.unsupported);
      }
    },
  );

  test('platformOverride forces the backend capture uses', () async {
    // The override exists so headless CI can exercise capture paths; without
    // it every capture would return null and the fakes would never run.
    final plain = ScreenshotService();
    plain.dirProvider = () async => tempDir;
    // Force a display-less env so the no-override probe returns unsupported
    // on any host (desktop sessions have DISPLAY set).
    plain.envProvider = () => {};
    plain.runCommand = (executable, arguments) async {
      if (executable == 'which') {
        const tools = {'maim', 'slop', 'xdotool', 'xrandr'};
        return (tools.contains(arguments.first) ? 0 : 1, '', '');
      }
      if (executable == 'xrandr') {
        return (
          0,
          'HDMI-1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 527mm x 296mm\n',
          '',
        );
      }
      if (executable == 'maim') {
        File(
          arguments.last,
        ).writeAsBytesSync(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]));
        return (0, '', '');
      }
      return (1, '', 'not found');
    };

    expect(await plain.detectPlatform(), ScreenshotPlatform.unsupported);
    expect(await plain.capture(ScreenshotKind.fullscreen), isNull);

    plain.platformOverride = () async => ScreenshotPlatform.x11;
    final item = await plain.capture(ScreenshotKind.fullscreen);
    expect(item, isNotNull);
    expect(File(item!.path).existsSync(), isTrue);
  });

  group('screenshot manager operations', () {
    test('rename sets the display name and trims it', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);
      expect(item, isNotNull);

      service.rename(item!.id, '  invoice  ');

      expect(service.items.first.name, 'invoice');
      expect(service.items.first.displayName, 'invoice');
    });

    test(
      'an empty name falls back to the file name without extension',
      () async {
        final item = await service.capture(ScreenshotKind.fullscreen);
        service.rename(item!.id, '');

        expect(service.items.first.name, '');
        final fileName = item.path.split('/').last;
        expect(
          service.items.first.displayName,
          fileName.replaceAll('.png', ''),
        );
      },
    );

    test('setHidden toggles the hidden flag', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);

      service.setHidden(item!.id, true);
      expect(service.items.first.hidden, isTrue);

      service.setHidden(item.id, false);
      expect(service.items.first.hidden, isFalse);
    });

    test('editOcrText replaces the recognized text', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);

      service.editOcrText(item!.id, '  corrected  ');

      expect(service.items.first.ocrText, 'corrected');
    });

    test('relativePath is null for a path outside the folder', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);
      service.directoryOverride = '/some/other/folder';

      expect(service.relativePath(item!), isNull);
    });

    test('relativePath strips the screenshot folder prefix', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);
      service.directoryOverride = tempDir.path;

      final relative = service.relativePath(item!);
      expect(relative, isNotNull);
      expect(relative, item.path.substring('${tempDir.path}/'.length));
      expect(relative, isNot(contains('/')));
    });

    test('relativePath is null when no folder override is set', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);
      service.directoryOverride = '';

      expect(service.relativePath(item!), isNull);
    });

    test('crop rejects a rectangle outside the image', () async {
      final item = await service.capture(ScreenshotKind.fullscreen);
      // the fake capture writes a 4-byte file that is not a valid PNG,
      // so decoding fails and the crop is refused
      final cropped = await service.crop(
        item!,
        const ScreenshotCropRect(left: 0, top: 0, width: 10, height: 10),
      );

      expect(cropped, isNull);
    });

    test('crop replaces the image with the cropped region', () async {
      // the default fake capture writes a 4-byte stub; write a real
      // 40x30 PNG instead so the crop can be decoded and verified
      service.runCommand = (executable, arguments) async {
        if (executable == 'which') {
          const tools = {'maim', 'slop', 'xdotool', 'xrandr'};
          return (tools.contains(arguments.first) ? 0 : 1, '', '');
        }
        if (executable == 'maim') {
          final source = img.Image(40, 30);
          img.fill(source, img.Color.fromRgb(10, 20, 30));
          File(
            arguments.last,
          ).writeAsBytesSync(Uint8List.fromList(img.encodePng(source)));
          return (0, '', '');
        }
        return (1, '', '');
      };

      final item = await service.capture(ScreenshotKind.fullscreen);
      expect(item, isNotNull);

      final size = await service.imageSize(item!);
      expect(size, isNotNull);
      expect(size!.width, 40);
      expect(size.height, 30);

      final cropped = await service.crop(
        item,
        const ScreenshotCropRect(left: 5, top: 5, width: 20, height: 10),
      );
      expect(cropped, isNotNull);

      final croppedSize = await service.imageSize(cropped!);
      expect(croppedSize, isNotNull);
      expect(croppedSize!.width, 20);
      expect(croppedSize.height, 10);
      expect(cropped.path, isNot(item.path));
    });

    test('crop leaves the item list length unchanged', () async {
      service.runCommand = (executable, arguments) async {
        if (executable == 'which') {
          const tools = {'maim', 'slop', 'xdotool', 'xrandr'};
          return (tools.contains(arguments.first) ? 0 : 1, '', '');
        }
        if (executable == 'maim') {
          final source = img.Image(40, 30);
          img.fill(source, img.Color.fromRgb(10, 20, 30));
          File(
            arguments.last,
          ).writeAsBytesSync(Uint8List.fromList(img.encodePng(source)));
          return (0, '', '');
        }
        return (1, '', '');
      };

      final item = await service.capture(ScreenshotKind.fullscreen);
      final before = service.items.length;

      await service.crop(
        item!,
        const ScreenshotCropRect(left: 0, top: 0, width: 10, height: 10),
      );

      expect(service.items.length, before);
    });
  });

  group('wayland output names', () {
    test('only the unindented lines are outputs', () {
      // wlr-randr prints one block per output: the name at column 0
      // and its properties indented.
      const out = '''
DP-1
  Physical size: 597mm x 336mm
  Enabled: yes
  Position: 0,0
  Scale: 1.00
  Transform: 0
  Mode: 1920x1080
HDMI-A-1
  Physical size: 600mm x 340mm
  Enabled: yes
  Position: 1920,0
  Scale: 1.00
  Transform: 0
  Mode: 1920x1080
''';
      expect(ScreenshotService.parseWaylandOutputNames(out), [
        'DP-1',
        'HDMI-A-1',
      ]);
    });

    test('the property lines are not counted as outputs', () {
      // the old parser matched every line, so the monitor count was
      // inflated and the per-monitor capture picked the wrong output
      const out = '''
DP-1
  Position: 0,0
  Mode: 1920x1080
  Transform: 0
''';
      final names = ScreenshotService.parseWaylandOutputNames(out);
      expect(names, hasLength(1));
      expect(names.first, 'DP-1');
    });

    test('empty output yields no names', () {
      expect(ScreenshotService.parseWaylandOutputNames(''), isEmpty);
    });
  });

  group('region selection styling', () {
    test('the slurp style asks for a yellow border and a text box', () {
      final args = ScreenshotService.slurpStyleArgs();
      expect(args, containsAllInOrder(['-c', '#FFFF00FF']));
      expect(args, containsAllInOrder(['-w', '4']));
      // -B is the option box: the background the dimensions text sits on
      expect(args, containsAllInOrder(['-B', '#3C3C3C40']));
    });

    test('the slop style asks for a thick yellow border', () {
      final args = ScreenshotService.slopStyleArgs();
      // slop 7.x takes the border thickness as -b and RGBA floats for
      // the colour
      expect(args, containsAllInOrder(['-b', '4']));
      expect(args, containsAllInOrder(['-c', '1,1,0,1']));
    });
  });
}
