import 'package:flutter/foundation.dart';

/// One OCR attempt, as recorded for debugging.
class OcrDebugEntry {
  final DateTime time;

  /// Where the run came from: screenshot, auto, live, search, clipboard.
  final String source;

  /// The engine that ran, as its enum name.
  final String engine;

  /// The language the recognizer was asked for.
  final String language;

  final Duration duration;
  final bool success;

  /// The recognizer's error, when it failed.
  final String? error;

  /// The recognized text (or the translation when one ran).
  final String text;

  /// The translation, when auto-translate produced one.
  final String? translation;

  const OcrDebugEntry({
    required this.time,
    required this.source,
    required this.engine,
    required this.language,
    required this.duration,
    required this.success,
    required this.text,
    this.error,
    this.translation,
  });

  /// A one-line summary for the debug list.
  String get summary {
    final status = success ? 'ok' : 'failed';
    return '$status · $engine · $language · ${duration.inMilliseconds} ms';
  }
}

/// Bounded in-memory log of OCR runs.
///
/// The OCR pipeline swallows engine errors on purpose (a failed auto-OCR
/// must not break a capture), which used to make a missing tesseract
/// binary look like "OCR does nothing". Every run records here so the
/// OCR screen can show the last error and the exact engine/language.
class OcrDebugLog extends ChangeNotifier {
  OcrDebugLog({this.maxEntries = 50});

  static final OcrDebugLog instance = OcrDebugLog();

  final int maxEntries;
  final List<OcrDebugEntry> _entries = [];

  /// Newest first.
  List<OcrDebugEntry> get entries => List.unmodifiable(_entries);

  OcrDebugEntry? get last => _entries.isEmpty ? null : _entries.first;

  void record(OcrDebugEntry entry) {
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
  }

  /// Convenience wrapper around [record] that times [run].
  Future<T> measure<T>({
    required String source,
    required String engine,
    required String language,
    required Future<T> Function() run,
    required bool Function(T value) isSuccess,
    required String Function(T value) textOf,
    String? Function(T value)? errorOf,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final value = await run();
      watch.stop();
      record(
        OcrDebugEntry(
          time: DateTime.now(),
          source: source,
          engine: engine,
          language: language,
          duration: watch.elapsed,
          success: isSuccess(value),
          text: textOf(value),
          error: errorOf?.call(value),
        ),
      );
      return value;
    } catch (e) {
      watch.stop();
      record(
        OcrDebugEntry(
          time: DateTime.now(),
          source: source,
          engine: engine,
          language: language,
          duration: watch.elapsed,
          success: false,
          text: '',
          error: e.toString(),
        ),
      );
      rethrow;
    }
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }
}
