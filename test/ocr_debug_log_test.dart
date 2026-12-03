import 'package:flutter_test/flutter_test.dart';
import 'package:lang/core/services/ocr_debug_log.dart';

void main() {
  test('measure records a successful run with its text and timing', () async {
    final log = OcrDebugLog();
    final result = await log.measure<String>(
      source: 'screenshot',
      engine: 'tesseract',
      language: 'ja',
      run: () async => 'recognized text',
      isSuccess: (text) => text.isNotEmpty,
      textOf: (text) => text,
    );

    expect(result, 'recognized text');
    expect(log.entries, hasLength(1));
    final entry = log.last!;
    expect(entry.success, isTrue);
    expect(entry.source, 'screenshot');
    expect(entry.engine, 'tesseract');
    expect(entry.language, 'ja');
    expect(entry.text, 'recognized text');
    expect(entry.error, isNull);
  });

  test('measure records an engine error instead of swallowing it', () async {
    final log = OcrDebugLog();
    final result = await log.measure<String>(
      source: 'screenshot',
      engine: 'tesseract',
      language: 'ja',
      run: () async => '',
      isSuccess: (text) => text.isNotEmpty,
      textOf: (text) => text,
      errorOf: (_) => 'tesseract binary not found',
    );

    expect(result, '');
    expect(log.last!.success, isFalse);
    expect(log.last!.error, 'tesseract binary not found');
  });

  test('a thrown recognizer is recorded and rethrown', () async {
    final log = OcrDebugLog();
    await expectLater(
      log.measure<String>(
        source: 'clipboard',
        engine: 'easyocr',
        language: 'en',
        run: () async => throw StateError('boom'),
        isSuccess: (text) => true,
        textOf: (text) => text,
      ),
      throwsStateError,
    );

    expect(log.last!.success, isFalse);
    expect(log.last!.error, contains('boom'));
  });

  test('the log keeps only the newest entries', () {
    final log = OcrDebugLog(maxEntries: 2);
    for (var i = 0; i < 3; i++) {
      log.record(
        OcrDebugEntry(
          time: DateTime(2026, 1, 1, 0, 0, i),
          source: 'screenshot',
          engine: 'tesseract',
          language: 'ja',
          duration: Duration.zero,
          success: true,
          text: '$i',
        ),
      );
    }

    expect(log.entries, hasLength(2));
    expect(log.entries.first.text, '2');
    expect(log.entries.last.text, '1');
  });
}
