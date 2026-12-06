import 'package:lang/data/datasources/remote/ichi_moe_service.dart';
import 'package:lang/data/datasources/remote/mdbg_service.dart';
import 'package:lang/data/datasources/remote/wiktionary_lookup_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/utils/html_sanitizer.dart';

/// Dictionary lookups for a machine with no installed dictionaries.
///
/// The local pipeline (sqlite entries) serves the same languages from
/// installed Yomichan archives; this service is the online substitute
/// so the app still looks words up when the database is empty. The
/// same remote scrapers the analyze screen already offers keep working:
/// ichi.moe for Japanese, mdbg for Chinese, Wiktionary for Korean.
class RemoteFallbackService {
  RemoteFallbackService({
    IchiMoeService? ichiMoe,
    MdbgService? mdbg,
    WiktionaryLookupService? wiktionary,
    this.cacheDuration = const Duration(minutes: 10),
  }) : _ichiMoe = ichiMoe ?? IchiMoeService(),
       _mdbg = mdbg ?? MdbgService(),
       _wiktionary = wiktionary ?? WiktionaryLookupService();

  final IchiMoeService _ichiMoe;
  final MdbgService _mdbg;
  final WiktionaryLookupService _wiktionary;

  /// Languages this service covers (the dictionary-backed set).
  static const Set<String> languages = {'ja', 'zh', 'ko'};

  /// Maximum number of memoized lookups.
  static const int cacheLimit = 200;

  /// How long a memoized result stays usable, so scrolling back over
  /// already-seen words does not re-fetch them.
  final Duration cacheDuration;

  /// Lookups in flight, keyed by "language:override:word". A burst of
  /// overlapping requests — per-keystroke lookups of growing prefixes,
  /// several screens asking at once — collapses into one network call
  /// per distinct word instead of one call per keystroke.
  final Map<String, Future<AnalyzedWord?>> _inFlight = {};
  final Map<String, _CacheEntry> _cache = {};

  /// Look [word] up over the network, or null when nothing was found
  /// (offline, no gloss, or a language with no scrapable source).
  Future<AnalyzedWord?> lookup(
    String word,
    String language, {
    String? sentence,
    String wiktionaryOverride = 'auto',
  }) async {
    final query = word.trim();
    // A single latin letter or punctuation mark is never a word worth
    // a request. A single code point can still be a whole word in
    // Korean (one syllable block) or Japanese (one kanji), so only
    // ASCII single characters are skipped.
    if (query.length < 2 && query.codeUnitAt(0) < 0x3000) return null;

    final key = '$language:$wiktionaryOverride:$query';
    final cached = _cache[key];
    if (cached != null &&
        DateTime.now().difference(cached.at) < cacheDuration) {
      return cached.result;
    }
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _lookup(
      query,
      language,
      sentence: sentence,
      wiktionaryOverride: wiktionaryOverride,
    );
    _inFlight[key] = future;
    try {
      final result = await future;
      _cache[key] = _CacheEntry(result, DateTime.now());
      if (_cache.length > cacheLimit) _cache.remove(_cache.keys.first);
      return result;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<AnalyzedWord?> _lookup(
    String word,
    String language, {
    String? sentence,
    String wiktionaryOverride = 'auto',
  }) async {
    switch (language) {
      case 'ja':
        return _lookupJapanese(word, sentence: sentence);
      case 'zh':
        return _lookupChinese(word, sentence: sentence);
      case 'ko':
        return _wiktionaryLookup(
          word,
          language,
          sentence: sentence,
          override: wiktionaryOverride,
        );
      default:
        return null;
    }
  }

  Future<AnalyzedWord?> _lookupJapanese(String word, {String? sentence}) async {
    final entries = await _ichiMoe.search(word);
    final defs = <String>[];
    for (final entry in entries) {
      for (final d in entry.definitions) {
        // scrapers may hand back inline markup; the card renders plain
        // text, so strip it here rather than trusting each source
        final trimmed = HtmlSanitizer.stripTags(d);
        if (trimmed.isNotEmpty && !defs.contains(trimmed)) defs.add(trimmed);
      }
    }
    if (defs.isEmpty) return null;
    return AnalyzedWord(
      word: word,
      sentence: sentence,
      ichiMoeDefinitions: defs,
      sourceDictionary: 'ichi.moe',
    );
  }

  Future<AnalyzedWord?> _lookupChinese(String word, {String? sentence}) async {
    final entry = await _mdbg.lookupWord(word);
    if (entry == null || entry.definitions.isEmpty) return null;
    return AnalyzedWord(
      word: entry.word,
      reading: entry.pinyin.isEmpty ? null : entry.pinyin,
      sentence: sentence,
      mdbgData: MdbgData(
        pinyin: entry.pinyin,
        definitions: entry.definitions,
        traditional: entry.traditional,
        simplified: entry.simplified,
      ),
      sourceDictionary: 'mdbg',
    );
  }

  Future<AnalyzedWord?> _wiktionaryLookup(
    String word,
    String language, {
    String? sentence,
    required String override,
  }) async {
    if (!WiktionaryLookupService.isSupported(language, override: override)) {
      return null;
    }
    final groups = await _wiktionary.lookup(word, language, override: override);
    final defs = [
      for (final d in _flattenWiktionary(groups)) HtmlSanitizer.stripTags(d),
    ].where((d) => d.isNotEmpty).toList();
    if (defs.isEmpty) return null;
    return AnalyzedWord(
      word: word,
      sentence: sentence,
      wiktionaryDefinitions: defs,
      sourceDictionary: 'wiktionary',
    );
  }

  /// Flatten a group list to '(pos) definition' lines.
  static List<String> _flattenWiktionary(List<WiktionaryDefinition> defs) {
    final flat = <String>[];
    for (final group in defs) {
      final prefix = group.partOfSpeech.isEmpty
          ? ''
          : '(${group.partOfSpeech}) ';
      for (final d in group.definitions) {
        flat.add('$prefix$d');
      }
    }
    return flat;
  }
}

/// One memoized lookup, with the time it completed.
class _CacheEntry {
  final AnalyzedWord? result;
  final DateTime at;

  const _CacheEntry(this.result, this.at);
}
