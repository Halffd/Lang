// File picker: the filter arguments a portal-less zenity dialog is built
// with, and the extension normalization both it and the in-app dialog
// use. The picker that opens through FilePicker.platform is the desktop
// portal's own dialog and cannot be driven from a unit test.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/file_picker_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FilePickerService.nativePickFileOverride = null;
    FilePickerService.nativeSaveFileOverride = null;
    FilePickerService.nativePickDirectoryOverride = null;
    FilePickerService.shellCommandOverride = null;
  });

  group('extension normalization', () {
    test('strips leading dots and lowercases', () {
      expect(FilePickerService.normalizeExtensions('json'), 'json');
      expect(FilePickerService.normalizeExtensions('.JSON'), 'json');
      expect(FilePickerService.normalizeExtensions(' *.Json '), 'json');
    });

    test('keeps the last dotted segment of a full filename', () {
      expect(FilePickerService.normalizeExtensions('deck.apkg'), 'apkg');
    });

    test('an extension with no separator survives', () {
      expect(FilePickerService.normalizeExtensions('wav'), 'wav');
    });
  });

  group('zenity filters', () {
    // The picker has no focus/greyed-out-listing control we own, but a
    // filter-less zenity invocation lists nothing at all, which is what
    // "the file picker does not display any files" reports. Both filters
    // must be present: the supported formats first (that is what zenity
    // selects on open) and an all-files entry so a differently named
    // file stays reachable.
    test('a format list produces a filter and an all-files fallback', () {
      expect(FilePickerService.normalizeExtensions('json'), 'json');
      final filter = FilePickerService.zenityFilters(['json']);
      expect(
        filter,
        containsAllInOrder([
          '--file-filter=JSON | *.json',
          '--file-filter=All files | *',
        ]),
      );
    });

    test('dotted and mixed-case extensions collapse to one pattern', () {
      final filter = FilePickerService.zenityFilters(['.Wav', 'MP3']);
      expect(
        filter.singleWhere((f) => f.startsWith('--file-filter=WAV')),
        isNotNull,
      );
      expect(filter.first, contains('WAV, MP3 | *.wav *.mp3'));
    });

    test('no requested formats means no filter argument', () {
      expect(FilePickerService.zenityFilters(const []), isEmpty);
    });
  });

  group('picker cancellation and fallback', () {
    Future<BuildContext> pumpPickerHost(WidgetTester tester) async {
      late BuildContext pickerContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              pickerContext = context;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      return pickerContext;
    }

    testWidgets('native cancellation opens no fallback picker', (tester) async {
      final context = await pumpPickerHost(tester);
      var shellCalled = false;
      FilePickerService.nativePickFileOverride = () async => null;
      FilePickerService.shellCommandOverride = (tool, arguments) async {
        shellCalled = true;
        return (0, '/tmp/should-not-open.json', '');
      };

      final picked = await FilePickerService.pickFile(
        // ignore: use_build_context_synchronously
        context,
        extensions: ['json'],
      );

      expect(picked, isNull);
      expect(shellCalled, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('native exceptions fall back with valid JSON filters', (
      tester,
    ) async {
      final context = await pumpPickerHost(tester);
      final calls = <(String, List<String>)>[];
      FilePickerService.nativePickFileOverride = () async =>
          throw Exception('native picker unavailable');
      FilePickerService.shellCommandOverride = (tool, arguments) async {
        calls.add((tool, arguments));
        return (0, '/tmp/deck.json\n', '');
      };

      final picked = await FilePickerService.pickFile(
        // ignore: use_build_context_synchronously
        context,
        extensions: ['json'],
      );

      expect(picked, '/tmp/deck.json');
      expect(calls, hasLength(1));
      expect(calls.single.$1, 'zenity');
      expect(
        calls.single.$2,
        containsAll([
          '--file-filter=JSON | *.json',
          '--file-filter=All files | *',
        ]),
      );
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('shell cancellation does not cascade to another picker', (
      tester,
    ) async {
      final context = await pumpPickerHost(tester);
      final tools = <String>[];
      FilePickerService.nativePickFileOverride = () async =>
          throw Exception('native picker unavailable');
      FilePickerService.shellCommandOverride = (tool, arguments) async {
        tools.add(tool);
        return (1, '', 'cancelled');
      };

      final picked = await FilePickerService.pickFile(
        // ignore: use_build_context_synchronously
        context,
        extensions: ['json'],
      );

      expect(picked, isNull);
      expect(tools, ['zenity']);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('save cancellation opens no fallback picker', (tester) async {
      final context = await pumpPickerHost(tester);
      var shellCalled = false;
      FilePickerService.nativeSaveFileOverride = () async => null;
      FilePickerService.shellCommandOverride = (tool, arguments) async {
        shellCalled = true;
        return (0, '/tmp/should-not-open.json', '');
      };

      final saved = await FilePickerService.saveFile(
        // ignore: use_build_context_synchronously
        context,
        fileName: 'deck.json',
        extensions: ['json'],
      );

      expect(saved, isNull);
      expect(shellCalled, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });
}
