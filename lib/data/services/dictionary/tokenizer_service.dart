import 'package:lang_core/lang_core.dart' as core;

import 'package:lang/database/database_manager.dart';
import 'package:lang/domain/entities/dictionary.dart';
import 'package:lang/utils/japanese_grammar.dart';
import 'package:sqflite/sqflite.dart' show Database;

/// App-side adapter over the shared [core.Tokenizer].
///
/// Segmentation, de-conjugation fallback and language detection live in
/// lang_core; this class only implements the [core.DictionaryDb] and
/// [core.Deconjugator] ports over the yomichan sqlite database and
/// keeps the pre-existing public surface (tokenize/detectLanguage/
/// splitSentences) so existing call sites are unchanged.
class TokenizerService implements core.DictionaryDb, core.Deconjugator {
  core.Tokenizer? _tokenizer;

  core.Tokenizer get _impl =>
      _tokenizer ??= core.Tokenizer(db: this, deconjugator: this);

  // The tokenizer asks for the longest match at every character
  // position; long texts revisit the same words constantly (particles,
  // repeated vocabulary), so results are memoized with a bounded LRU.
  // One entry per position-query, keyed by the candidate list.
  static const int _cacheLimit = 20000;
  final Map<String, core.DictMatch?> _matchCache = {};
  final Map<String, core.DictMatch?> _exactCache = {};

  core.DictMatch? _cacheGet(Map<String, core.DictMatch?> cache, String key) {
    if (!cache.containsKey(key)) return null;
    final hit = cache.remove(key);
    // A stored null is a valid cached "no match" — reinsert it so the
    // next lookup at this position does not re-query the database.
    cache[key] = hit;
    return hit;
  }

  /// Only treats a stored null as a hit when the key is present.
  bool _cacheHas(Map<String, core.DictMatch?> cache, String key) =>
      cache.containsKey(key);

  void _cachePut(
    Map<String, core.DictMatch?> cache,
    String key,
    core.DictMatch? value,
  ) {
    if (cache.length >= _cacheLimit) {
      cache.remove(cache.keys.first);
    }
    cache[key] = value;
  }

  /// Drop memoized matches (after a dictionary import/delete).
  void clearCaches() {
    _matchCache.clear();
    _exactCache.clear();
  }

  @override
  Future<core.DictMatch?> longestMatch(List<String> candidates) async {
    if (candidates.isEmpty) return null;
    final key = candidates.join('\u0000');
    if (_cacheHas(_matchCache, key)) return _cacheGet(_matchCache, key);

    final match = await _longestMatchUncached(candidates);
    _cachePut(_matchCache, key, match);
    return match;
  }

  Future<core.DictMatch?> _longestMatchUncached(List<String> candidates) async {
    final db = await DatabaseManager().database;

    // Candidates arrive longest-first. A candidate can match an entry
    // by its term (解読) or by its reading (かいどく) — the reading
    // match is what keeps kana compounds whole. One combined query
    // covers both columns; picking still prefers term matches per
    // candidate, so a kanji term かい must not beat the reading
    // かいどく of 解読.
    final rows = await _queryEntryCandidates(db, candidates);

    // index the rows by their key so the candidate scan is a lookup
    final termByKey = <String, Map<String, Object?>>{};
    final readingByKey = <String, Map<String, Object?>>{};
    for (final row in rows) {
      termByKey.putIfAbsent(row['term'] as String? ?? '', () => row);
      final reading = (row['reading'] as String? ?? '').trim();
      if (reading.isNotEmpty) {
        readingByKey.putIfAbsent(reading, () => row);
        readingByKey.putIfAbsent(_toHiragana(reading), () => row);
      }
    }

    Map<String, Object?>? bestRow;
    String? bestCandidate;
    for (final candidate in candidates) {
      // term match: the surface is the entry's term
      final termHit = termByKey[candidate];
      if (termHit != null) {
        bestRow = termHit;
        bestCandidate = candidate;
        break;
      }
      // reading match: the surface is the entry's reading (or its
      // kana-normalized form)
      final readingHit =
          readingByKey[candidate] ?? readingByKey[_toHiragana(candidate)];
      if (readingHit != null) {
        bestRow = readingHit;
        bestCandidate = candidate;
        break;
      }
    }
    if (bestRow == null || bestCandidate == null) return null;

    final match = _matchFromRow(bestRow);
    // The match covers the source surface that matched, not the kanji
    // term — carry the covered length so the tokenizer slices right.
    return core.DictMatch(
      term: match.term,
      reading: match.reading,
      definition: match.definition,
      tags: match.tags,
      matchLength: bestCandidate.length,
    );
  }

  /// Rows whose term or reading equals one of [candidates] (or their
  /// kana-normalized variants), most popular first. One query instead
  /// of the term-then-reading pair this used to be.
  Future<List<Map<String, Object?>>> _queryEntryCandidates(
    Database db,
    List<String> candidates,
  ) async {
    final keys = <String>{};
    for (final c in candidates) {
      keys.add(c);
      keys.add(_toHiragana(c));
      keys.add(_toKatakana(c));
    }
    if (keys.isEmpty) return const [];
    final keyList = keys.toList(growable: false);
    final placeholders = List.filled(keyList.length, '?').join(',');
    return db.query(
      'entries',
      where: 'term IN ($placeholders) OR reading IN ($placeholders)',
      whereArgs: [...keyList, ...keyList],
      orderBy: 'popularity DESC',
      limit: 64,
    );
  }

  static String _toHiragana(String s) {
    final buf = StringBuffer();
    for (final r in s.runes) {
      // katakana → hiragana
      buf.writeCharCode((r >= 0x30A1 && r <= 0x30F6) ? r - 0x60 : r);
    }
    return buf.toString();
  }

  static String _toKatakana(String s) {
    final buf = StringBuffer();
    for (final r in s.runes) {
      // hiragana → katakana
      buf.writeCharCode((r >= 0x3041 && r <= 0x3096) ? r + 0x60 : r);
    }
    return buf.toString();
  }

  @override
  Future<core.DictMatch?> exactMatch(String term) async {
    if (_cacheHas(_exactCache, term)) return _cacheGet(_exactCache, term);
    final db = await DatabaseManager().database;
    final results = await db.query(
      'entries',
      where: 'term = ?',
      whereArgs: [term],
      limit: 1,
    );
    final match = results.isEmpty ? null : _matchFromRow(results.first);
    _cachePut(_exactCache, term, match);
    return match;
  }

  @override
  List<String> deconjugate(String surface) =>
      JapaneseGrammar.getAllPossibleForms(surface);

  core.DictMatch _matchFromRow(Map<String, Object?> row) {
    final entry = DictionaryEntry.fromJson(row);
    return core.DictMatch(
      term: entry.term,
      reading: entry.reading,
      definition: entry.definitions.isNotEmpty ? entry.definitions.first : '',
      tags: entry.tags,
    );
  }

  /// ISO 639-1 code for [text] — the same detector [tokenize] uses.
  String detectLanguage(String text) => _impl.detectLanguage(text);

  Future<List<core.Token>> tokenize(String text) => _impl.tokenize(text);

  /// Tokenize [text] and group the tokens into sentences in one pass.
  ///
  /// The sentence boundaries come from [options], so Chinese/Japanese/
  /// custom splits all flow through the same path.
  Future<List<core.TextSentence>> segment(
    String text, {
    core.SentenceSplitOptions options = const core.SentenceSplitOptions(),
  }) => _impl.segment(text, options: options);

  /// Split text into sentences (surface → sentence).
  Map<String, String> splitSentences(List<core.Token> tokens) =>
      _impl.splitSentences(tokens);
}
