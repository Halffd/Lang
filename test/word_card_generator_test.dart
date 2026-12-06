// WordCardGenerator: the shared pipeline the speech and OCR screens
// drive. The dedupe rule, the deck cap and the label format live here,
// so both screens behave the same.

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/lookup_service.dart';
import 'package:lang/core/services/word_card_generator.dart';
import 'package:lang/domain/entities/analyzed_word.dart';

void main() {
  group('textsFor', () {
    test('word, reading and first definition on one line', () {
      final labels = WordCardGenerator.textsFor([
        AnalyzedWord(
          word: '食べる',
          reading: 'たべる',
          ichiMoeDefinitions: const ['to eat', 'to have a meal'],
        ),
      ]);
      expect(labels, hasLength(1));
      expect(labels.first, contains('食べる'));
      expect(labels.first, contains('たべる'));
      expect(labels.first, contains('to eat'));
    });

    test('a card with no definition still shows its word', () {
      final labels = WordCardGenerator.textsFor([
        AnalyzedWord(word: 'unresolved'),
      ]);
      expect(labels, ['unresolved']);
    });

    test('the local dictionary definition is used, || split', () {
      final labels = WordCardGenerator.textsFor([
        AnalyzedWord(
          word: '猫',
          reading: 'ねこ',
          localDefinitions: const [
            {'definition': 'cat||feline animal'},
          ],
        ),
      ]);
      expect(labels.first, contains('cat'));
      expect(labels.first, isNot(contains('||')));
    });

    test('parallel to the input', () {
      final cards = [
        AnalyzedWord(word: 'a'),
        AnalyzedWord(word: 'b'),
        AnalyzedWord(word: 'c'),
      ];
      expect(WordCardGenerator.textsFor(cards), hasLength(3));
    });
  });

  group('generate', () {
    test('a second pass adds nothing new for the same text', () async {
      final generator = WordCardGenerator(lookup: _StubLookup());
      final first = await generator.generate('食べる 飲む', 'ja');
      expect(first.newCards, hasLength(2));

      final second = await generator.generate('食べる 飲む', 'ja');
      expect(second.newCards, isEmpty);
      expect(second.cards, hasLength(2));
    });

    test('blank text produces nothing', () async {
      final generator = WordCardGenerator(lookup: _StubLookup());
      final result = await generator.generate('   ', 'ja');
      expect(result.isEmpty, isTrue);
    });

    test('the deck is capped', () async {
      final generator = WordCardGenerator(
        lookup: _StubLookup(count: WordCardGenerator.maxDeck + 25),
      );
      final result = await generator.generate('word', 'ja');
      expect(result.cards, hasLength(WordCardGenerator.maxDeck));
      expect(generator.length, WordCardGenerator.maxDeck);
    });

    test('isGenerating blocks a concurrent pass', () async {
      final lookup = _GatedLookup();
      final generator = WordCardGenerator(lookup: lookup);
      final running = generator.generate('食べる', 'ja');
      expect(generator.isGenerating, isTrue);
      // A pass that starts while one runs is a no-op, not a pile-up.
      final second = await generator.generate('飲む', 'ja');
      expect(second.newCards, isEmpty);
      lookup.release();
      await running;
      expect(generator.isGenerating, isFalse);
    });

    test('clear empties the deck and forgets the seen words', () async {
      final generator = WordCardGenerator(lookup: _StubLookup());
      await generator.generate('食べる', 'ja');
      expect(generator.isEmpty, isFalse);

      generator.clear();
      expect(generator.isEmpty, isTrue);

      // After clearing, the same word is new again.
      final again = await generator.generate('食べる', 'ja');
      expect(again.newCards, isNotEmpty);
    });
  });
}

/// Lookup stub: reports [count] distinct surfaces for any text.
///
/// LookupService is concrete, so this overrides only the one method the
/// generator calls and leaves the rest at noSuchMethod.
class _StubLookup extends LookupService {
  _StubLookup({this.count = 2});

  final int count;

  @override
  Future<List<AnalyzedWord>> generateWordCards(
    String text,
    String language, {
    String wiktionaryOverride = 'auto',
    Set<String> excludeWords = const {},
    int limit = 50,
  }) async {
    final out = <AnalyzedWord>[];
    for (var i = 0; i < limit && i < count; i++) {
      // Distinct surfaces the stub never repeats for the same text.
      final surface = '$text-$i';
      if (excludeWords.contains(surface)) continue;
      out.add(
        AnalyzedWord(word: surface, ichiMoeDefinitions: ['definition of $i']),
      );
    }
    return out;
  }
}

/// Stub held until [release], so a concurrent pass can be attempted
/// while the first is in flight.
class _GatedLookup extends _StubLookup {
  bool _released = false;

  @override
  Future<List<AnalyzedWord>> generateWordCards(
    String text,
    String language, {
    String wiktionaryOverride = 'auto',
    Set<String> excludeWords = const {},
    int limit = 50,
  }) async {
    while (!_released) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return super.generateWordCards(
      text,
      language,
      wiktionaryOverride: wiktionaryOverride,
      excludeWords: excludeWords,
      limit: limit,
    );
  }

  void release() => _released = true;
}
