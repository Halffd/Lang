// File picker: the filter arguments a portal-less zenity dialog is built
// with, and the extension normalization both it and the in-app dialog
// use. The picker that opens through FilePicker.platform is the desktop
// portal's own dialog and cannot be driven from a unit test.

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/file_picker_service.dart';

void main() {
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
          '--file-filter=JSON (*.json)',
          '--file-filter=All files (*)',
        ]),
      );
    });

    test('dotted and mixed-case extensions collapse to one pattern', () {
      final filter = FilePickerService.zenityFilters(['.Wav', 'MP3']);
      expect(
        filter.singleWhere((f) => f.startsWith('--file-filter=WAV')),
        isNotNull,
      );
      expect(filter.first, contains('WAV, MP3 (*.wav *.mp3)'));
    });

    test('no requested formats means no filter argument', () {
      expect(FilePickerService.zenityFilters(const []), isEmpty);
    });
  });
}
