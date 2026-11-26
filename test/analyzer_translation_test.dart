import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AnalyzerProvider translation state', () {
    late AnalyzerProvider provider;

    setUp(() {
      provider = AnalyzerProvider();
    });

    test('initial translation state empty', () {
      expect(provider.getSentenceTranslation('x'), '');
      expect(provider.getFullTranslation(), '');
      expect(provider.isTranslating, false);
    });

    test('translateSentences without sentences is a no-op', () async {
      await provider.translateSentences();
      expect(provider.isTranslating, false);
      expect(provider.getFullTranslation(), '');
    });

    test('translateSentences handles service failure gracefully', () async {
      // provider.appState null -> google provider -> network call
      // fails in test env -> caught -> state stays empty
      provider.testSetSentences({'s1': 'こんにちは'});
      await provider.translateSentences();
      expect(provider.isTranslating, false);
      // no crash; translation may stay empty (offline test env)
    });

    test('test helpers keep stats in sync with injected data', () {
      provider.testSetSentences({'s1': 'one two', 's2': 'three'});
      provider.testSetAnalyzedWords([
        AnalyzedWord(word: 'one'),
        AnalyzedWord(word: 'two'),
      ]);
      expect(provider.analysisStats.totalSentences, 2);
      expect(provider.analysisStats.analyzedWords, 2);
      expect(provider.analysisStats.uniqueWords, 2);
    });

    test('starts uninitialized without a spurious error', () {
      expect(provider.isReady, isFalse);
      expect(provider.initError, isNull);
    });

    test('dictionary changes invalidate cached analyses', () {
      final before = provider.dictionaryVersion;
      provider.invalidateDictionaryCaches();
      expect(provider.dictionaryVersion, before + 1);
    });

    test('fallback cards keep word surfaces but drop punctuation', () {
      final word = AnalyzerProvider.fallbackWord(' 日本語 ', '文です。');
      expect(word, isNotNull);
      expect(word!.word, '日本語');
      expect(word.sentence, '文です。');
      expect(word.localDefinitions, isEmpty);

      expect(AnalyzerProvider.fallbackWord('。', '文です。'), isNull);
      expect(AnalyzerProvider.fallbackWord('   ', '文です。'), isNull);
    });
  });
}
