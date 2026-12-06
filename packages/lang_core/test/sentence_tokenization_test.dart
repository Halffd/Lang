import 'package:lang_core/lang_core.dart';
import 'package:test/test.dart';

/// A db that matches only exact terms, by term.
class _FakeDb implements DictionaryDb {
  _FakeDb(this.terms);

  final Set<String> terms;

  @override
  Future<DictMatch?> longestMatch(List<String> candidates) async {
    for (final c in candidates) {
      if (terms.contains(c)) {
        return DictMatch(
          term: c,
          reading: '',
          definition: 'def:$c',
          matchLength: c.length,
        );
      }
    }
    return null;
  }

  @override
  Future<DictMatch?> exactMatch(String term) async => terms.contains(term)
      ? DictMatch(term: term, reading: '', definition: 'def:$term')
      : null;
}

List<String> _surfaces(List<Token> tokens) =>
    [for (final t in tokens) t.surface];

void main() {
  // The tokenizer must reach every word in a sentence. A bug that
  // emitted only the first word and then stopped left the rest of the
  // text invisible to analysis, card generation and counts.
  group('every word in a sentence is tokenized', () {
    test('Japanese: kana words are separated by punctuation', () async {
      final t = Tokenizer(db: _FakeDb(const {}));
      final tokens = await t.tokenize('あ、い');
      expect(_surfaces(tokens), ['あ', '、', 'い']);
    });

    test('Japanese: a kanji word then an unmatched kana word', () async {
      final t = Tokenizer(db: _FakeDb(const {'日本'}));
      final tokens = await t.tokenize('日本です');
      expect(_surfaces(tokens), ['日本', 'です']);
    });

    test('Japanese: several words in one sentence', () async {
      final t = Tokenizer(db: _FakeDb(const {'私', 'は', '日本'}));
      final tokens = await t.tokenize('私は日本語を勉強します');
      expect(
        _surfaces(tokens),
        ['私', 'は', '日本', '語', 'を', '勉強', 'します'],
      );
    });

    test('Chinese: Han runs are separated by punctuation', () async {
      final t = Tokenizer(db: _FakeDb(const {}));
      final tokens = await t.tokenize('我、你');
      expect(_surfaces(tokens), ['我', '、', '你']);
    });

    test('European: whitespace words are all produced', () async {
      final t = Tokenizer();
      final tokens = await t.tokenize('the quick brown fox');
      expect(_surfaces(tokens), ['the', 'quick', 'brown', 'fox']);
    });

    test('European: punctuation between words', () async {
      final t = Tokenizer();
      final tokens = await t.tokenize('hello, world');
      expect(_surfaces(tokens), ['hello', ',', 'world']);
    });

    test('segment() covers the whole text', () async {
      final t = Tokenizer(db: _FakeDb(const {'日本'}));
      final sentences = await t.segment('日本です。私は勉強します。');
      // two sentences, and every word present in one of them
      expect(sentences, hasLength(2));
      final all =
          sentences.expand((s) => s.tokens).map((t) => t.surface).toList();
      expect(
        all,
        containsAll(['日本', 'です', '。', '私', 'は', '勉強', 'します', '。']),
      );
    });

    test('a long sentence keeps tokenizing past the first word', () async {
      final t = Tokenizer();
      final tokens = await t.tokenize('one two three four five six');
      expect(tokens, hasLength(6));
      expect(_surfaces(tokens).last, 'six');
    });
  });
}
