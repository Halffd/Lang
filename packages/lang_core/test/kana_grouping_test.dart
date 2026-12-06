import 'package:lang_core/lang_core.dart';
import 'package:test/test.dart';

/// A db that knows exactly the entries it is given: candidates are
/// matched by term only, so a kana surface with no entry stays
/// unmatched (that is the case this test covers).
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
  Future<DictMatch?> exactMatch(String term) async =>
      terms.contains(term)
          ? DictMatch(term: term, reading: '', definition: 'def:$term')
          : null;
}

List<String> _surfaces(List<Token> tokens) => [for (final t in tokens) t.surface];

void main() {
  test('unmatched kana words stay whole, not one token per character', () async {
    final t = Tokenizer(db: _FakeDb(const {}));
    final tokens = await t.tokenize('ありがとう');

    expect(
      _surfaces(tokens),
      ['ありがとう'],
      reason: 'a kana word with no dictionary entry is one surface',
    );
    expect(tokens.single.partOfSpeech, 'character');
    expect(tokens.single.endIndex - tokens.single.startIndex, 5);
  });

  test('dictionary terms still win over kana grouping', () async {
    final t = Tokenizer(db: _FakeDb({'日本', '語'}));
    final tokens = await t.tokenize('日本語');

    expect(_surfaces(tokens), ['日本', '語']);
    expect(tokens.first.definition, 'def:日本');
  });

  test('a kana word inside a kanji sentence groups correctly', () async {
    final t = Tokenizer(db: _FakeDb(const {'日本'}));
    final tokens = await t.tokenize('日本ふたたび');

    expect(_surfaces(tokens), ['日本', 'ふたたび']);
    // offsets slice the source: 日本 is 0..2, ふたたび is 2..6
    expect(tokens[1].startIndex, 2);
    expect(tokens[1].endIndex, 6);
  });

  test('punctuation still splits a kana run', () async {
    final t = Tokenizer(db: _FakeDb(const {}));
    final tokens = await t.tokenize('すごい、わるい');

    expect(_surfaces(tokens), ['すごい', '、', 'わるい']);
    expect(tokens[1].partOfSpeech, 'punctuation');
  });

  test('katakana runs keep the prolonged mark attached', () async {
    final t = Tokenizer(db: _FakeDb(const {}));
    final tokens = await t.tokenize('ラーメン');

    expect(_surfaces(tokens), ['ラーメン']);
  });

  test('kanaRunLength measures the run length', () {
    expect(Tokenizer.kanaRunLength('すごいわるい', 0), 6);
    expect(Tokenizer.kanaRunLength('すごいわるい', 3), 3);
    expect(Tokenizer.kanaRunLength('日本語', 0), 0);
    expect(Tokenizer.kanaRunLength('ラーメン', 0), 4);
  });
  hanTests();
}
class _HanOnlyDb implements DictionaryDb {
  @override
  Future<DictMatch?> longestMatch(List<String> candidates) async => null;

  @override
  Future<DictMatch?> exactMatch(String term) async => null;
}

void hanTests() {
  test('unmatched Han runs stay whole, not one token per character', () async {
    final t = Tokenizer(db: _HanOnlyDb());
    final tokens = await t.tokenize('你好');
    expect(_surfaces(tokens), ['你好']);
    expect(tokens.single.endIndex - tokens.single.startIndex, 2);
  });

  test('a Han sentence groups into its runs', () async {
    final t = Tokenizer(db: _HanOnlyDb());
    final tokens = await t.tokenize('我喜欢中文。');
    expect(_surfaces(tokens), ['我喜欢中文', '。']);
  });

  test('dictionary terms still win over Han grouping', () async {
    final t = Tokenizer(db: _FakeDb(const {'中国', '語'}));
    final tokens = await t.tokenize('中国語');
    expect(_surfaces(tokens), ['中国', '語']);
    expect(tokens.first.definition, 'def:中国');
  });

  test('hanRunLength measures the run length', () {
    expect(Tokenizer.hanRunLength('你好世界', 0), 4);
    expect(Tokenizer.hanRunLength('你好。', 0), 2);
    expect(Tokenizer.hanRunLength('あ你好', 0), 0);
  });

}
