import 'package:lang/data/datasources/remote/ichi_moe_service.dart';
import 'package:lang/data/datasources/remote/mdbg_service.dart';
import 'package:lang/data/datasources/remote/wiktionary_lookup_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';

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
  }) : _ichiMoe = ichiMoe ?? IchiMoeService(),
       _mdbg = mdbg ?? MdbgService(),
       _wiktionary = wiktionary ?? WiktionaryLookupService();

  final IchiMoeService _ichiMoe;
  final MdbgService _mdbg;
  final WiktionaryLookupService _wiktionary;

  /// Languages this service covers (the dictionary-backed set).
  static const Set<String> languages = {'ja', 'zh', 'ko'};

  /// Look [word] up over the network, or null when nothing was found
  /// (offline, no gloss, or a language with no scrapable source).
  Future<AnalyzedWord?> lookup(
    String word,
    String language, {
    String? sentence,
    String wiktionaryOverride = 'auto',
  }) async {
    if (word.trim().isEmpty) return null;
    switch (language) {
      case 'ja':
        return _lookupJapanese(word, sentence: sentence);
      case 'zh':
        return _lookupChinese(word, sentence: sentence);
      case 'ko':
        return _wiktionaryLookup(word, language, override: wiktionaryOverride);
      default:
        return null;
    }
  }

  Future<AnalyzedWord?> _lookupJapanese(
    String word, {
    String? sentence,
  }) async {
    final entries = await _ichiMoe.search(word);
    final defs = <String>[];
    for (final entry in entries) {
      for (final d in entry.definitions) {
        final trimmed = d.trim();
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

  Future<AnalyzedWord?> _lookupChinese(
    String word, {
    String? sentence,
  }) async {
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
    final defs = _flattenWiktionary(groups);
    if (defs.isEmpty) return null;
    return AnalyzedWord(
      word: word,
      sentence: sentence,
      wiktionaryDefinitions: defs,
      sourceDictionary: 'wiktionary',
    );
  }

  /// Flatten a group list to '(pos) definition' lines.
  static List<String> _flattenWiktionary(
    List<WiktionaryDefinition> defs,
  ) {
    final flat = <String>[];
    for (final group in defs) {
      final prefix =
          group.partOfSpeech.isEmpty ? '' : '(${group.partOfSpeech}) ';
      for (final d in group.definitions) {
        flat.add('$prefix$d');
      }
    }
    return flat;
  }
}