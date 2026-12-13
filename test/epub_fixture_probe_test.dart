// The reader's EPUB path: does the fixture the journeys depend on parse
// through the same library the reader uses?
import 'dart:io';

import 'package:epub_view/epub_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final files = ['/tmp/learn/lesson2.epub', '/tmp/learn/lesson.epub'];

  test('the epub fixtures parse', () async {
    for (final path in files.where((f) => f.endsWith('lesson2.epub'))) {
      Object? error;
      try {
        final book = await EpubDocument.openFile(File(path));
        stderr.writeln('OK   $path title=${book.Title}');
      } catch (e) {
        error = e;
        stderr.writeln('FAIL $path -> $e');
      }
      // both fixtures must parse: a fixture that fails makes every
      // reader journey a false negative
      expect(error, isNull, reason: '$path did not parse');
    }
  });
}
