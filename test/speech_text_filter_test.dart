// The speech transcript filter: a character-group/regex setting that
// drops segments from the transcript and from "copy all". An invalid
// user regex must disable the filter rather than hide everything.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/storage_service.dart';
import 'package:lang/domain/entities/app_state.dart';

void main() {
  late StorageService storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
  });

  test('the filter defaults to empty (nothing hidden)', () {
    final appState = AppState(storage);
    expect(appState.speechTextFilter, '');
    expect(appState.speechTextFilterRegExp, isNull);
  });

  test('a character-group filter compiles into a working regexp', () {
    final appState = AppState(storage);
    appState.setSpeechTextFilter('[\\u3040-\\u30ff\\u4e00-\\u9fff]');

    final regex = appState.speechTextFilterRegExp;
    expect(regex, isNotNull);
    expect(regex!.hasMatch('犬が走る'), isTrue);
    expect(regex.hasMatch('the weather is nice'), isFalse);
  });

  test('an invalid regex disables the filter instead of hiding all', () {
    final appState = AppState(storage);
    appState.setSpeechTextFilter('[unclosed');

    expect(appState.speechTextFilter, '[unclosed');
    expect(appState.speechTextFilterRegExp, isNull);
  });

  test('the filter persists and survives a reload', () async {
    SharedPreferences.setMockInitialValues({});
    final storage1 = StorageService();
    await storage1.init();
    final first = AppState(storage1);
    first.setSpeechTextFilter('[a-z]+');

    // a fresh instance reads the same persisted value
    final second = AppState(storage1);
    expect(second.speechTextFilter, '[a-z]+');
    expect(second.speechTextFilterRegExp!.hasMatch('abc'), isTrue);
  });

  test('ruby defaults to on (auto furigana/pinyin)', () {
    final appState = AppState(storage);
    expect(appState.speechRuby, isTrue);
    expect(appState.readingStyle, 'auto');
  });

  test('turning ruby off stores the off style', () {
    final appState = AppState(storage);
    appState.setSpeechRuby(false);
    expect(appState.readingStyle, 'off');
    appState.setSpeechRuby(true);
    expect(appState.readingStyle, 'auto');
  });
}