import 'package:flutter_test/flutter_test.dart';

import 'package:lang/data/datasources/remote/ichi_moe_service.dart';
import 'package:lang/data/datasources/remote/mdbg_service.dart';
import 'package:lang/data/datasources/remote/wiktionary_lookup_service.dart';
import 'package:lang/data/services/dictionary/remote_fallback_service.dart';
import 'package:lang/domain/entities/dictionary.dart' as model;

List<model.DictionaryEntry> _entry(String term, List<String> defs) => [
  model.DictionaryEntry(
    dictionaryId: 999,
    term: term,
    reading: '',
    definitions: defs,
    termTags: const ['ichi.moe'],
  ),
];

/// ichi.moe stub: one entry, two glosses.
class _FakeIchiMoe extends IchiMoeService {
  @override
  Future<List<model.DictionaryEntry>> search(
    String term, {
    bool useRomaji = true,
  }) async => _entry('走る', ['to run', 'to make a run']);
}

/// ichi.moe stub that returns an entry with no glosses.
class _IchiMoeNoGlosses extends IchiMoeService {
  @override
  Future<List<model.DictionaryEntry>> search(
    String term, {
    bool useRomaji = true,
  }) async => _entry('です', const []);
}

class _FakeMdbg extends MdbgService {
  @override
  Future<MdbgEntry?> lookupWord(String word) async => MdbgEntry(
    word: '你好',
    pinyin: 'nǐ hǎo',
    definitions: const ['hello', 'hi'],
  );
}

class _FakeWiktionary extends WiktionaryLookupService {
  @override
  Future<List<WiktionaryDefinition>> lookup(
    String word,
    String language, {
    String override = 'auto',
  }) async => const [
    WiktionaryDefinition(
      language: 'ko',
      partOfSpeech: 'Noun',
      definitions: ['a dog'],
    ),
  ];
}

void main() {
  test('ja: ichi.moe glosses become the card definitions', () async {
    final svc = RemoteFallbackService(ichiMoe: _FakeIchiMoe());
    final card = await svc.lookup('走る', 'ja');

    expect(card, isNotNull);
    expect(card!.word, '走る');
    expect(card.ichiMoeDefinitions, ['to run', 'to make a run']);
    expect(card.sourceDictionary, 'ichi.moe');
  });

  test('ja: no glosses still means no card', () async {
    final svc = RemoteFallbackService(
      ichiMoe: _IchiMoeNoGlosses(),
      wiktionary: _FakeWiktionary(),
    );
    expect(await svc.lookup('です', 'ja'), isNull);
  });

  test('zh: mdbg entry carries the pinyin as the reading', () async {
    final svc = RemoteFallbackService(mdbg: _FakeMdbg());
    final card = await svc.lookup('你好', 'zh');

    expect(card!.word, '你好');
    expect(card.reading, 'nǐ hǎo');
    expect(card.mdbgData!.definitions, ['hello', 'hi']);
    expect(card.sourceDictionary, 'mdbg');
  });

  test('ko: wiktionary lines flatten to (pos) definition', () async {
    final svc = RemoteFallbackService(wiktionary: _FakeWiktionary());
    final card = await svc.lookup('개', 'ko');

    expect(card!.wiktionaryDefinitions, ['(Noun) a dog']);
    expect(card.sourceDictionary, 'wiktionary');
  });

  test(
    'language with no scrapable source: null without a network call',
    () async {
      final svc = RemoteFallbackService(
        ichiMoe: _IchiMoeNoGlosses(),
        mdbg: _FakeMdbg(),
        wiktionary: _FakeWiktionary(),
      );
      expect(await svc.lookup('word', 'en'), isNull);
    },
  );
}
