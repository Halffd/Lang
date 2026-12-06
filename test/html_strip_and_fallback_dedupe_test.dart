// Scraped dictionary definitions must arrive as plain text, and the
// network fallback must not hammer a source once per keystroke.

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/domain/entities/dictionary.dart' as model;

import 'package:lang/data/datasources/remote/ichi_moe_service.dart';
import 'package:lang/data/datasources/remote/mdbg_service.dart';
import 'package:lang/data/datasources/remote/wiktionary_lookup_service.dart';
import 'package:lang/data/services/dictionary/remote_fallback_service.dart';
import 'package:lang/utils/html_sanitizer.dart';

/// ichi.moe stub that records how many times it was asked and returns
/// glosses that still carry inline markup.
class _RecordingIchiMoe extends IchiMoeService {
  int calls = 0;
  final List<String> seen = [];

  @override
  Future<List<model.DictionaryEntry>> search(
    String term, {
    bool useRomaji = true,
  }) async {
    calls++;
    seen.add(term);
    return _entry('走る', const [
      '<span>to run</span>',
      '<div>to make a run</div>',
    ]);
  }
}

class _NoGlossIchiMoe extends IchiMoeService {
  @override
  Future<List<model.DictionaryEntry>> search(
    String term, {
    bool useRomaji = true,
  }) async => _entry(term, const []);
}

List<model.DictionaryEntry> _entry(String term, List<String> defs) => [
  model.DictionaryEntry(
    dictionaryId: 999,
    term: term,
    reading: '',
    definitions: defs,
    termTags: const ['ichi.moe'],
  ),
];

void main() {
  group('stripTags', () {
    test('drops tags and decodes entities', () {
      expect(HtmlSanitizer.stripTags('<span>to read</span>'), 'to read');
      expect(HtmlSanitizer.stripTags('<p>caf&eacute;</p>'), 'café');
      expect(HtmlSanitizer.stripTags('<b>a</b> <i>b</i>'), 'a b');
    });

    test('a definition built from tags has no markup left', () {
      final html =
          '<div class="gloss"><ul><li>animal</li><li>to run</li></ul></div>';
      final text = HtmlSanitizer.stripTags(html);
      expect(text.contains('<'), isFalse);
      expect(text.contains('>'), isFalse);
      expect(text.contains('animal'), isTrue);
      expect(text.contains('to run'), isTrue);
    });

    test('plain text passes through unchanged', () {
      expect(HtmlSanitizer.stripTags('plain definition'), 'plain definition');
      expect(HtmlSanitizer.stripTags(''), '');
    });

    test('block boundaries do not glue words together', () {
      expect(HtmlSanitizer.stripTags('</div><div>next'), 'next');
      expect(HtmlSanitizer.stripTags('one</p><p>two').contains('one'), isTrue);
    });
  });

  group('network fallback coalescing', () {
    test(
      'a burst of overlapping lookups issues one request per word',
      () async {
        final ichi = _RecordingIchiMoe();
        final service = RemoteFallbackService(
          ichiMoe: ichi,
          mdbg: _MdbgEmpty(),
          wiktionary: _WiktionaryEmpty(),
        );

        // the same prefix asked three times at once (three screens, or a
        // keystroke burst): only one network call
        final results = await Future.wait([
          service.lookup('走る', 'ja'),
          service.lookup('走る', 'ja'),
          service.lookup('走る', 'ja'),
        ]);
        expect(ichi.calls, 1);
        expect(results.every((r) => r != null), isTrue);
        expect(results.first!.ichiMoeDefinitions, ['to run', 'to make a run']);
      },
    );

    test('the same word twice in a row is answered from the cache', () async {
      final ichi = _RecordingIchiMoe();
      final service = RemoteFallbackService(
        ichiMoe: ichi,
        mdbg: _MdbgEmpty(),
        wiktionary: _WiktionaryEmpty(),
      );
      await service.lookup('走る', 'ja');
      await service.lookup('走る', 'ja');
      await service.lookup('走る', 'ja');
      expect(ichi.calls, 1);
    });

    test('a single latin letter never reaches the network', () async {
      final ichi = _RecordingIchiMoe();
      final service = RemoteFallbackService(
        ichiMoe: ichi,
        mdbg: _MdbgEmpty(),
        wiktionary: _WiktionaryEmpty(),
      );
      expect(await service.lookup('a', 'ja'), isNull);
      expect(ichi.calls, 0);
    });

    test('a single kanji or korean syllable is still a word', () async {
      final ichi = _RecordingIchiMoe();
      final service = RemoteFallbackService(
        ichiMoe: ichi,
        mdbg: _MdbgEmpty(),
        wiktionary: _WiktionaryEmpty(),
      );
      expect(await service.lookup('犬', 'ja'), isNotNull);
      expect(ichi.calls, 1);
    });

    test('distinct words are still looked up separately', () async {
      final ichi = _RecordingIchiMoe();
      final service = RemoteFallbackService(
        ichiMoe: ichi,
        mdbg: _MdbgEmpty(),
        wiktionary: _WiktionaryEmpty(),
      );
      await Future.wait([
        service.lookup('走る', 'ja'),
        service.lookup('読む', 'ja'),
      ]);
      expect(ichi.calls, 2);
      expect(ichi.seen, containsAll(['走る', '読む']));
    });

    test('a failed lookup is not cached as a permanent answer', () async {
      final service = RemoteFallbackService(
        ichiMoe: _NoGlossIchiMoe(),
        mdbg: _MdbgEmpty(),
        wiktionary: _WiktionaryEmpty(),
      );
      expect(await service.lookup('わるい', 'ja'), isNull);
    });
  });
}

class _MdbgEmpty extends MdbgService {
  @override
  Future<MdbgEntry?> lookupWord(String word) async => null;
}

class _WiktionaryEmpty extends WiktionaryLookupService {
  @override
  Future<List<WiktionaryDefinition>> lookup(
    String word,
    String language, {
    String override = 'auto',
  }) async => const [];
}
