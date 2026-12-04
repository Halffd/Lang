import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lang_core/lang_core.dart' show SentenceSplitOptions, Tokenizer;
import 'package:lang/core/services/history_service.dart';
import 'package:lang/data/datasources/local_translation_service.dart';
import 'package:lang/core/services/lookup_service.dart';
import 'package:lang/data/repositories/import_service.dart';
import 'package:lang/data/repositories/translation_service.dart';
import 'package:lang/data/services/dictionary/yomichan_service.dart';
import 'package:lang/data/services/dictionary/tokenizer_service.dart';
import 'package:lang/data/services/dictionary/remote_fallback_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/dictionary.dart';
import 'package:lang/domain/entities/translation_model.dart';
import 'package:lang/utils/recursive_lookup.dart';
import 'package:lang/domain/entities/app_state.dart';

/// Whole-input metrics for the analyze screen's stat chips.
class AnalysisStats {
  /// Characters in the analyzed input.
  final int totalCharacters;

  /// Sentences the input segmented into.
  final int totalSentences;

  /// Raw word tokens in the input.
  final int totalWordTokens;

  /// Distinct word surfaces.
  final int uniqueWords;

  /// Words that produced a card.
  final int analyzedWords;

  const AnalysisStats({
    this.totalCharacters = 0,
    this.totalSentences = 0,
    this.totalWordTokens = 0,
    this.uniqueWords = 0,
    this.analyzedWords = 0,
  });

  AnalysisStats copyWith({
    int? totalCharacters,
    int? totalSentences,
    int? totalWordTokens,
    int? uniqueWords,
    int? analyzedWords,
  }) {
    return AnalysisStats(
      totalCharacters: totalCharacters ?? this.totalCharacters,
      totalSentences: totalSentences ?? this.totalSentences,
      totalWordTokens: totalWordTokens ?? this.totalWordTokens,
      uniqueWords: uniqueWords ?? this.uniqueWords,
      analyzedWords: analyzedWords ?? this.analyzedWords,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AnalysisStats &&
      other.totalCharacters == totalCharacters &&
      other.totalSentences == totalSentences &&
      other.totalWordTokens == totalWordTokens &&
      other.uniqueWords == uniqueWords &&
      other.analyzedWords == analyzedWords;

  @override
  int get hashCode => Object.hash(
    totalCharacters,
    totalSentences,
    totalWordTokens,
    uniqueWords,
    analyzedWords,
  );
}

/// One finished analysis, kept so re-submitting the same input
/// restores instantly instead of re-tokenizing everything.
class _AnalysisResult {
  final List<AnalyzedWord> words;
  final Map<String, String> sentences;
  final List<String> sentenceTexts;
  final AnalysisStats stats;

  const _AnalysisResult({
    required this.words,
    required this.sentences,
    required this.sentenceTexts,
    required this.stats,
  });
}

/// Unified dictionary service that delegates to specialized services
class AnalyzerProvider extends ChangeNotifier {
  /// Query handed to the search screen; the search screen's own
  /// provider (app-scoped, same instance) picks it up in initState.
  static String? pendingSearchQuery;

  /// App state hook, set at startup so profile dictionary settings
  /// (priority/conditions) can gate and order search results.
  AppState? appState;

  final YomichanService _yomichanService = YomichanService();

  /// The shared dictionary service. Read-only consumers (the global
  /// search overlay) look up entries through it without disturbing this
  /// provider's own analysis/search state.
  YomichanService get yomichan => _yomichanService;
  final TokenizerService _tokenizerService = TokenizerService();
  final LookupService _lookup = LookupService.instance;

  /// Network lookups used when the local dictionary has nothing to say
  /// — a fresh install with no imported dictionaries yet must still
  /// search rather than silently return nothing.
  final RemoteFallbackService _fallback = RemoteFallbackService();

  /// Languages routed through Yomichan (CJK dictionaries). Everything
  /// else goes to Wiktionary.
  static const _yomichanLanguages = {'ja', 'zh', 'ko'};

  /// Punctuation-only tokens are never real word cards. This is used
  /// for the first-run fallback where no dictionary entry is available.
  static final RegExp _wordLikeSurface = RegExp(r'[\p{L}\p{N}]', unicode: true);

  StreamSubscription<int>? _dictionaryChangeSubscription;

  // Translations (sentence-level and full-text)
  TranslationService? _translationService;
  final Map<String, String> _sentenceTranslations = {};
  String _fullTranslation = '';
  bool _isTranslating = false;
  String _lastTranslatedText = '';

  // Settings
  String _currentLanguage = 'ja';
  int _itemsPerRow = 2;

  /// Minimum card height in logical pixels. 0 = cards size to their
  /// content (the default); a positive value pins every card in a row
  /// to at least that height so rows stay aligned.
  int _cardHeight = 0;
  int _itemsPerPage = 50;
  int _pageChars = 0; // 0 = unlimited characters per page
  bool _showIchiMoe = true;
  bool _showWiktionary = true;
  bool _showKanji = true;
  bool _showEtymology = true;
  int _searchLimit = 100;

  // State
  List<AnalyzedWord> _analyzedWords = [];
  Map<String, String> _sentences = {};
  List<String> _sentenceTexts = [];
  List<AnalyzedWord> _searchResults = [];
  bool _isSearching = false;
  bool _isLoading = false;

  /// Set once the dictionary database + user data are ready. Distinct
  /// from "has results": a healthy empty database is ready but has no
  /// cards, while a failed init must be shown as an error/retry.
  bool _isReady = false;
  String? _initError;

  // Whole-input metrics for the analyze screen's stat chips: how many
  // sentences the text segmented into, how many word surfaces it
  // contains, and how many of those produced a card.
  AnalysisStats _analysisStats = const AnalysisStats();

  // Increments per analyzeText call; in-flight enrichment checks it
  // between sentences so switching texts mid-run drops stale results.
  int _generation = 0;

  // Finished analyses keyed by text+config. Re-submitting the same
  // text (or flipping back to a previous language/config) restores
  // instantly instead of re-tokenizing and re-looking-up everything.
  static const int _analysisCacheLimit = 4;
  final Map<String, _AnalysisResult> _analysisCache = {};

  /// Bumped whenever dictionary data changes (import/delete/refresh)
  /// so cached analyses produced against an empty database cannot be
  /// restored after dictionaries arrive.
  int _dictionaryVersion = 0;

  // Pagination
  int _currentPage = 0;

  // User data
  List<Map<String, dynamic>> _installedDictionaries = [];
  List<Map<String, dynamic>> _savedWords = [];
  List<String> _history = [];

  // Filter/Sort/Group
  WordFilter _filter = WordFilter();
  WordSortBy _sortBy = WordSortBy.frequency;
  bool _sortAscending = false;
  WordGroupBy _groupBy = WordGroupBy.none;

  // Getters
  String get currentLanguage => _currentLanguage;
  int get itemsPerRow => _itemsPerRow;

  /// Minimum card height in logical pixels (0 = content-sized).
  int get cardHeight => _cardHeight;
  int get itemsPerPage => _itemsPerPage;
  bool get showIchiMoe => _showIchiMoe;
  bool get showWiktionary => _showWiktionary;
  bool get showKanji => _showKanji;
  bool get showEtymology => _showEtymology;
  int get searchLimit => _searchLimit;

  List<AnalyzedWord> get analyzedWords => _analyzedWords;
  Map<String, String> get sentences => _sentences;
  AnalysisStats get analysisStats => _analysisStats;
  List<AnalyzedWord> get searchResults => _searchResults;
  bool get isSearching => _isSearching;
  bool get isLoading => _isLoading;
  bool get isReady => _isReady;
  String? get initError => _initError;
  int get dictionaryVersion => _dictionaryVersion;
  int get currentPage => _currentPage;
  List<Map<String, dynamic>> get installedDictionaries =>
      _installedDictionaries;
  List<Map<String, dynamic>> get savedWords => _savedWords;
  List<String> get history => _history;

  WordFilter get filter => _filter;
  WordSortBy get sortBy => _sortBy;
  bool get sortAscending => _sortAscending;
  WordGroupBy get groupBy => _groupBy;

  // Computed: filtered, sorted, grouped words. Cached: the getter is
  // hit several times per frame (pagedWords, totalPages, sentenceGroups,
  // selection maths), and the full filter+sort pass is O(n log n) over
  // every analyzed word. Invalidated whenever any input changes.
  List<AnalyzedWord>? _filteredCache;

  void _invalidateFilteredCache() {
    _filteredCache = null;
    _sentenceGroupsCache = null;
  }

  List<AnalyzedWord> get _filteredSortedWords {
    final cached = _filteredCache;
    if (cached != null) return cached;
    var words = List<AnalyzedWord>.from(_analyzedWords);

    // Apply filters
    if (_filter.minFrequency != null) {
      words = words
          .where((w) => (w.frequency ?? 999999) >= _filter.minFrequency!)
          .toList();
    }
    if (_filter.maxFrequency != null) {
      words = words
          .where((w) => (w.frequency ?? 0) <= _filter.maxFrequency!)
          .toList();
    }
    if (_filter.hasDefinition == true) {
      words = words
          .where(
            (w) =>
                w.ichiMoeDefinitions.isNotEmpty ||
                w.localDefinitions.isNotEmpty ||
                (w.mdbgData?.definitions.isNotEmpty ?? false) ||
                w.wiktionaryHtml != null,
          )
          .toList();
    } else if (_filter.hasDefinition == false) {
      words = words
          .where(
            (w) =>
                w.ichiMoeDefinitions.isEmpty &&
                w.localDefinitions.isEmpty &&
                (w.mdbgData?.definitions.isEmpty ?? true) &&
                w.wiktionaryHtml == null,
          )
          .toList();
    }
    if (_filter.hasReading == true) {
      words = words
          .where(
            (w) =>
                (w.reading?.isNotEmpty ?? false) ||
                (w.mdbgData?.pinyin.isNotEmpty ?? false),
          )
          .toList();
    } else if (_filter.hasReading == false) {
      words = words
          .where(
            (w) =>
                (w.reading?.isEmpty ?? true) &&
                (w.mdbgData?.pinyin.isEmpty ?? true),
          )
          .toList();
    }
    if (_filter.hasKanji == true) {
      words = words.where((w) => w.kanjiList.isNotEmpty).toList();
    } else if (_filter.hasKanji == false) {
      words = words.where((w) => w.kanjiList.isEmpty).toList();
    }
    if (_filter.isSaved == true) {
      final savedWordSet = _savedWords.map((w) => w['word'] as String).toSet();
      words = words.where((w) => savedWordSet.contains(w.word)).toList();
    } else if (_filter.isSaved == false) {
      final savedWordSet = _savedWords.map((w) => w['word'] as String).toSet();
      words = words.where((w) => !savedWordSet.contains(w.word)).toList();
    }
    if (_filter.query?.isNotEmpty ?? false) {
      final q = _filter.query!.toLowerCase();
      words = words
          .where(
            (w) =>
                w.word.toLowerCase().contains(q) ||
                (w.reading?.toLowerCase().contains(q) ?? false) ||
                (w.mdbgData?.pinyin.toLowerCase().contains(q) ?? false) ||
                w.ichiMoeDefinitions.any((d) => d.toLowerCase().contains(q)) ||
                w.localDefinitions.any(
                  (d) => (d['definition'] as String? ?? '')
                      .toLowerCase()
                      .contains(q),
                ) ||
                (w.mdbgData?.definitions.any(
                      (d) => d.toLowerCase().contains(q),
                    ) ??
                    false),
          )
          .toList();
    }
    if (_filter.frequencyBands?.isNotEmpty ?? false) {
      words = words.where((w) {
        final freq = w.frequency ?? 999999;
        int band;
        if (freq <= 1000) {
          band = 0;
        } else if (freq <= 5000) {
          band = 1;
        } else if (freq <= 15000) {
          band = 2;
        } else {
          band = 3;
        }
        return _filter.frequencyBands!.contains(band);
      }).toList();
    }

    // Apply sort
    words.sort((a, b) {
      int cmp;
      switch (_sortBy) {
        case WordSortBy.word:
          cmp = a.word.compareTo(b.word);
          break;
        case WordSortBy.frequency:
          cmp = (a.frequency ?? 999999).compareTo(b.frequency ?? 999999);
          break;
        case WordSortBy.reading:
          cmp = (a.reading ?? '').compareTo(b.reading ?? '');
          break;
        case WordSortBy.kanjiCount:
          cmp = a.kanjiList.length.compareTo(b.kanjiList.length);
          break;
        case WordSortBy.definitionCount:
          final aCount =
              a.ichiMoeDefinitions.length +
              a.localDefinitions.length +
              (a.mdbgData?.definitions.length ?? 0);
          final bCount =
              b.ichiMoeDefinitions.length +
              b.localDefinitions.length +
              (b.mdbgData?.definitions.length ?? 0);
          cmp = aCount.compareTo(bCount);
          break;
        case WordSortBy.wordLength:
          cmp = a.word.length.compareTo(b.word.length);
          break;
      }
      return _sortAscending ? cmp : -cmp;
    });

    _filteredCache = words;
    return words;
  }

  List<AnalyzedWord> get pagedWords {
    final words = _filteredSortedWords;
    if (words.isEmpty) return [];
    final starts = _pageStarts;
    if (_currentPage < 0 || _currentPage >= starts.length) return [];
    final start = starts[_currentPage];
    final end = _currentPage + 1 < starts.length
        ? starts[_currentPage + 1]
        : words.length;
    return words.sublist(start, end);
  }

  int get totalPages {
    final words = _filteredSortedWords;
    if (words.isEmpty) return 0;
    return _pageStarts.length;
  }

  /// Character budget per page: sum of prompt+answer lengths of the
  /// words on that page. 0 disables the limit.
  int get pageChars => _pageChars;

  static int _wordChars(AnalyzedWord w) =>
      w.word.length +
      (w.reading?.length ?? 0) +
      w.ichiMoeDefinitions.fold<int>(0, (a, d) => a + d.length) +
      w.wiktionaryDefinitions.fold<int>(0, (a, d) => a + d.length);

  /// Page start indices honoring both the word-count limit
  /// ([itemsPerPage]) and the character limit ([pageChars]). Each page
  /// always takes at least one word so paging can never stall.
  List<int> get _pageStarts {
    final words = _filteredSortedWords;
    final starts = <int>[];
    final countLimited = _itemsPerPage > 0 && _itemsPerPage < 100000;
    var i = 0;
    while (i < words.length) {
      starts.add(i);
      var count = 0;
      var chars = 0;
      while (i < words.length) {
        final w = words[i];
        if (countLimited && count >= _itemsPerPage) break;
        final c = _wordChars(w);
        if (_pageChars > 0 && count > 0 && chars + c > _pageChars) break;
        chars += c;
        count++;
        i++;
      }
      if (count == 0) i++; // safety: a single oversized word still pages
    }
    return starts;
  }

  // ============================================================
  // Word/sentence selection model for keyboard navigation
  // ============================================================

  int _selectedWordIndex = -1;
  int _selectedSentenceIndex = -1;

  int get selectedWordIndex => _selectedWordIndex;
  int get selectedSentenceIndex => _selectedSentenceIndex;

  /// Sentences in document order.
  List<String> get sentenceList => _sentenceTexts;

  /// Number of distinct sentences in the analyzed text.
  int get sentenceCount => _sentenceTexts.length;

  /// Words grouped by sentence, in document order.
  /// Each entry: (sentence text, words in that sentence).
  ///
  /// Cached alongside the filtered list — one pass over the words
  /// instead of a sentence × word scan on every rebuild.
  List<MapEntry<String, List<AnalyzedWord>>>? _sentenceGroupsCache;

  List<MapEntry<String, List<AnalyzedWord>>> get sentenceGroups {
    final cached = _sentenceGroupsCache;
    if (cached != null) return cached;
    final buckets = <String, List<AnalyzedWord>>{};
    final orphans = <AnalyzedWord>[];
    final sentenceSet = _sentenceTexts.toSet();
    for (final w in _filteredSortedWords) {
      final s = (w.sentence ?? '').trim();
      if (s.isEmpty || !sentenceSet.contains(s)) {
        orphans.add(w);
      } else {
        buckets.putIfAbsent(s, () => []).add(w);
      }
    }
    final groups = <MapEntry<String, List<AnalyzedWord>>>[
      for (final s in _sentenceTexts)
        if (buckets.containsKey(s)) MapEntry(s, buckets[s]!),
    ];
    if (orphans.isNotEmpty) groups.add(MapEntry('', orphans));
    _sentenceGroupsCache = groups;
    return groups;
  }

  /// [sentenceGroups] restricted to the current page. Buckets the
  /// page's words by their sentence (O(page words)), ordered by
  /// document order — the screen renders this so pagination bounds
  /// grouped rendering too.
  List<MapEntry<String, List<AnalyzedWord>>> get pagedSentenceGroups {
    final pageWords = pagedWords;
    final buckets = <String, List<AnalyzedWord>>{};
    final orphans = <AnalyzedWord>[];
    final sentenceSet = _sentenceTexts.toSet();
    for (final w in pageWords) {
      final s = (w.sentence ?? '').trim();
      if (s.isEmpty || !sentenceSet.contains(s)) {
        orphans.add(w);
        continue;
      }
      buckets.putIfAbsent(s, () => []).add(w);
    }
    final groups = <MapEntry<String, List<AnalyzedWord>>>[
      for (final s in _sentenceTexts)
        if (buckets.containsKey(s)) MapEntry(s, buckets[s]!),
    ];
    if (orphans.isNotEmpty) groups.add(MapEntry('', orphans));
    return groups;
  }

  /// Currently selected word (or null).
  AnalyzedWord? get selectedWord {
    final words = _filteredSortedWords;
    if (_selectedWordIndex < 0 || _selectedWordIndex >= words.length) {
      return null;
    }
    return words[_selectedWordIndex];
  }

  /// Currently selected sentence text (or null).
  String? get selectedSentence {
    final sents = sentenceList;
    if (_selectedSentenceIndex < 0 || _selectedSentenceIndex >= sents.length) {
      return null;
    }
    return sents[_selectedSentenceIndex];
  }

  /// Index of [word] in the filtered+sorted list (by identity), -1 if absent.
  int indexOfFilteredSorted(AnalyzedWord word) {
    final words = _filteredSortedWords;
    for (int i = 0; i < words.length; i++) {
      if (identical(words[i], word) || words[i].word == word.word) return i;
    }
    return -1;
  }

  void selectWord(int index) {
    final words = _filteredSortedWords;
    if (index >= 0 && index < words.length) {
      _selectedWordIndex = index;
      // keep sentence selection in sync
      final sent = words[index].sentence?.trim();
      final sents = sentenceList;
      final sIdx = sents.indexOf(sent ?? '');
      if (sIdx >= 0) _selectedSentenceIndex = sIdx;
      notifyListeners();
    }
  }

  void selectSentence(int index) {
    final sents = sentenceList;
    if (index >= 0 && index < sents.length) {
      _selectedSentenceIndex = index;
      // select first word of that sentence
      final words = _filteredSortedWords;
      final wIdx = words.indexWhere(
        (w) => (w.sentence ?? '').trim() == sents[index],
      );
      if (wIdx >= 0) _selectedWordIndex = wIdx;
      notifyListeners();
    }
  }

  bool selectNextWord() {
    final words = _filteredSortedWords;
    if (words.isEmpty) return false;
    if (_selectedWordIndex < 0) {
      selectWord(0);
      return true;
    }
    if (_selectedWordIndex < words.length - 1) {
      selectWord(_selectedWordIndex + 1);
      return true;
    }
    return false;
  }

  bool selectPrevWord() {
    if (_selectedWordIndex <= 0) return false;
    selectWord(_selectedWordIndex - 1);
    return true;
  }

  bool selectNextSentence() {
    final sents = sentenceList;
    if (sents.isEmpty) return false;
    if (_selectedSentenceIndex < 0) {
      selectSentence(0);
      return true;
    }
    if (_selectedSentenceIndex < sents.length - 1) {
      selectSentence(_selectedSentenceIndex + 1);
      return true;
    }
    return false;
  }

  bool selectPrevSentence() {
    if (_selectedSentenceIndex <= 0) return false;
    selectSentence(_selectedSentenceIndex - 1);
    return true;
  }

  void selectFirstSentence() {
    final sents = sentenceList;
    if (sents.isNotEmpty) selectSentence(0);
  }

  void selectLastSentence() {
    final sents = sentenceList;
    if (sents.isNotEmpty) selectSentence(sents.length - 1);
  }

  /// Page containing the selected word (for auto-scroll sync).
  int get pageOfSelectedWord {
    if (_selectedWordIndex < 0) return _currentPage;
    final starts = _pageStarts;
    for (var p = 0; p < starts.length; p++) {
      final end = p + 1 < starts.length ? starts[p + 1] : 1 << 30;
      if (_selectedWordIndex >= starts[p] && _selectedWordIndex < end) {
        return p;
      }
    }
    return _currentPage;
  }

  void clearSelection() {
    _selectedWordIndex = -1;
    _selectedSentenceIndex = -1;
    notifyListeners();
  }

  // Grouped words for display
  Map<String, List<AnalyzedWord>> get groupedWords {
    final words = _filteredSortedWords;
    if (_groupBy == WordGroupBy.none) return {'All': words};

    final groups = <String, List<AnalyzedWord>>{};
    for (final word in words) {
      String key;
      switch (_groupBy) {
        case WordGroupBy.frequencyBand:
          final freq = word.frequency ?? 999999;
          if (freq <= 1000) {
            key = 'Top 1K (Very Common)';
          } else if (freq <= 5000) {
            key = '1K-5K (Common)';
          } else if (freq <= 15000) {
            key = '5K-15K (Uncommon)';
          } else {
            key = '15K+ (Rare)';
          }
          break;
        case WordGroupBy.firstChar:
          key = word.word.isNotEmpty ? word.word[0].toUpperCase() : '?';
          break;
        case WordGroupBy.kanjiCount:
          key = '${word.kanjiList.length} Kanji';
          break;
        case WordGroupBy.hasReading:
          key =
              (word.reading?.isNotEmpty ?? false) ||
                  (word.mdbgData?.pinyin.isNotEmpty ?? false)
              ? 'Has Reading'
              : 'No Reading';
          break;
        case WordGroupBy.hasDefinition:
          final hasDef =
              word.ichiMoeDefinitions.isNotEmpty ||
              word.localDefinitions.isNotEmpty ||
              (word.mdbgData?.definitions.isNotEmpty ?? false) ||
              word.wiktionaryHtml != null ||
              word.wiktionaryDefinitions.isNotEmpty;
          key = hasDef ? 'Has Definition' : 'No Definition';
          break;
        default:
          key = 'All';
      }
      groups.putIfAbsent(key, () => []).add(word);
    }
    final sortedKeys = groups.keys.toList()..sort();
    return Map.fromEntries(sortedKeys.map((k) => MapEntry(k, groups[k]!)));
  }

  // --- Settings Methods ---

  void setLanguage(String lang) {
    _currentLanguage = lang;
    notifyListeners();
  }

  Future<void> updateSetting(String key, dynamic value) async {
    if (key == 'itemsPerRow') {
      _itemsPerRow = (value as num).toInt().clamp(1, 12);
    }
    if (key == 'cardHeight') {
      // 0 = content-sized cards; otherwise a minimum height in px
      _cardHeight = (value as num).toInt().clamp(0, 600);
    }
    if (key == 'itemsPerPage') {
      _itemsPerPage = value;
      _currentPage = 0;
    }
    if (key == 'showIchiMoe') _showIchiMoe = value;
    if (key == 'showWiktionary') _showWiktionary = value;
    if (key == 'showKanji') _showKanji = value;
    if (key == 'showEtymology') _showEtymology = value;
    if (key == 'searchLimit') _searchLimit = value;
    if (key == 'pageChars') {
      _pageChars = (value as num).toInt().clamp(0, 1000000);
      _currentPage = 0;
    }
    notifyListeners();
  }

  void setFilter(WordFilter filter) {
    _filter = filter;
    _currentPage = 0;
    _invalidateFilteredCache();
    notifyListeners();
  }

  void clearFilters() {
    _filter = WordFilter();
    _currentPage = 0;
    _invalidateFilteredCache();
    notifyListeners();
  }

  void setSortBy(WordSortBy sortBy, {bool? ascending}) {
    if (_sortBy == sortBy && ascending == null) {
      _sortAscending = !_sortAscending;
    } else {
      _sortBy = sortBy;
      if (ascending != null) _sortAscending = ascending;
    }
    _invalidateFilteredCache();
    notifyListeners();
  }

  void setGroupBy(WordGroupBy groupBy) {
    _groupBy = groupBy;
    _invalidateFilteredCache();
    notifyListeners();
  }

  // --- Pagination Methods ---

  void nextPage() {
    if (_currentPage < totalPages - 1) {
      _currentPage++;
      notifyListeners();
    }
  }

  void prevPage() {
    if (_currentPage > 0) {
      _currentPage--;
      notifyListeners();
    }
  }

  void firstPage() {
    _currentPage = 0;
    notifyListeners();
  }

  void lastPage() {
    if (totalPages > 0) {
      _currentPage = totalPages - 1;
      notifyListeners();
    }
  }

  // --- Search Methods ---

  /// Direct dictionary lookup for the popup dictionary: returns
  /// profile-filtered results without touching screen state
  /// (no history, no isLoading, no searchResults mutation).
  Future<List<YomichanSearchResult>> lookupWordDirect(String query) async {
    if (query.trim().isEmpty) return const [];
    try {
      final results = await _yomichanService.lookupWord(
        query,
        _currentLanguage,
      );
      final dictSettings =
          appState?.yomitanOptions.activeProfile.dictionarySettings;
      final filtered = <YomichanSearchResult>[];
      for (final r in results) {
        final name = r.dictionary?.name ?? '';
        final s = dictSettings?.forDictionary(name);
        if (s != null && !s.enabled) continue;
        if (s != null && !s.hasNoConditions) {
          final matches = s.matches(
            term: r.entry.term,
            reading: r.entry.reading,
            lookupLanguage: _currentLanguage,
            tags: [...?r.entry.definitionTags, ...?r.entry.termTags],
          );
          if (!matches) continue;
        }
        filtered.add(r);
      }
      final sorted = dictSettings == null
          ? filtered
          : dictSettings.sortResults(filtered, (r) => r.dictionary?.name ?? '');
      if (sorted.isEmpty) {
        // popup dictionary with no installed dictionary: answer with the
        // online lookups the analyze screen already has, so the popup
        // shows a definition instead of nothing at all.
        final online = await _fallback.lookup(
          query,
          _currentLanguage,
          wiktionaryOverride: appState?.wiktionaryLanguage ?? 'auto',
        );
        final entry = _entryFromAnalyzedWord(query, online);
        if (entry == null) return const [];
        return [
          YomichanSearchResult(
            entry: entry,
            dictionary: null,
            pitches: const [],
            tones: const [],
            frequencies: const [],
          ),
        ];
      }
      return sorted;
    } catch (e) {
      debugPrint('popup lookup error: $e');
      return const [];
    }
  }

  Future<void> searchWord(String query) async {
    if (query.trim().isEmpty) return;
    _isSearching = true;
    notifyListeners();

    try {
      await addToHistory(query);
      HistoryService.instance.record(
        HistoryCategory.search,
        query,
        subtitle: _currentLanguage,
      );
      if (!_yomichanLanguages.contains(_currentLanguage)) {
        final def = await _enrichViaWiktionary(query, _currentLanguage);
        _searchResults = def == null ? [] : [def];
        return;
      }

      final results = await _yomichanService.lookupWord(
        query,
        _currentLanguage,
      );

      // profile-scoped dictionary settings: priority, conditions
      final dictSettings =
          appState?.yomitanOptions.activeProfile.dictionarySettings;
      final filtered = <YomichanSearchResult>[];
      for (final r in results) {
        final name = r.dictionary?.name ?? '';
        final s = dictSettings?.forDictionary(name);
        if (s != null && !s.enabled) continue;
        if (s != null && !s.hasNoConditions) {
          final matches = s.matches(
            term: r.entry.term,
            reading: r.entry.reading,
            lookupLanguage: _currentLanguage,
            tags: [...?r.entry.definitionTags, ...?r.entry.termTags],
          );
          if (!matches) continue;
        }
        filtered.add(r);
      }
      // sort: enabled/priority per profile settings
      final sorted = dictSettings == null
          ? filtered
          : dictSettings.sortResults(filtered, (r) => r.dictionary?.name ?? '');

      if (sorted.isEmpty) {
        // No installed dictionary covers this word. Fall back to the
        // network (ichi.moe / mdbg / Wiktionary) so a machine with an
        // empty database still searches. Without this the screen went
        // inert the moment the dictionary list emptied out.
        final online = await _fallback.lookup(
          query,
          _currentLanguage,
          wiktionaryOverride: appState?.wiktionaryLanguage ?? 'auto',
        );
        _searchResults = online == null ? [] : [online];
        return;
      }

      _searchResults = [
        for (final r in sorted) await _toAnalyzedWordRecursive(r, depth: 0),
      ];
    } catch (e) {
      debugPrint('Search error: $e');
      _searchResults = [];
    } finally {
      _isSearching = false;
      notifyListeners();
    }
  }

  /// Build an AnalyzedWord from a search result, attaching nested
  /// entries found inside its definitions (recursive lookup, max
  /// depth [RecursiveLookup.maxDepth]).
  Future<AnalyzedWord> _toAnalyzedWordRecursive(
    YomichanSearchResult r, {
    required int depth,
  }) async {
    final word = AnalyzedWord(
      word: r.entry.word,
      reading: AnalyzedWord.readingFor(
        language: _currentLanguage,
        term: r.entry.term,
        yomichanReading: r.entry.reading,
      ),
      frequency: r.entry.frequency,
      ichiMoeDefinitions: r.entry.definitions
          .where((d) => d.isNotEmpty)
          .toList(),
      sourceDictionary: r.dictionary?.name,
    );

    if (depth >= RecursiveLookup.maxDepth - 1) return word;

    // find sub-terms in the definitions
    final subTerms = RecursiveLookup.extractSubTerms(r.entry);
    if (subTerms.isEmpty) return word;

    final nested = <AnalyzedWord>[];
    for (final term in subTerms.take(RecursiveLookup.maxChildrenPerEntry)) {
      try {
        final childResults = await _yomichanService.lookupWord(
          term,
          _currentLanguage,
        );
        if (childResults.isEmpty) continue;
        final child = await _toAnalyzedWordRecursive(
          childResults.first,
          depth: depth + 1,
        );
        if (child.word != word.word) nested.add(child);
      } catch (_) {
        // sub lookups are best-effort
      }
    }
    return word.copyWith(nestedEntries: nested);
  }

  Future<AnalyzedWord?> lookupHistoryWord(String word) async {
    try {
      final result = await _yomichanService.enrichWord(
        word,
        _currentLanguage,
        showIchiMoe: _showIchiMoe,
        showWiktionary: _showWiktionary,
        showKanji: _showKanji,
        showEtymology: _showEtymology,
      );
      if (result != null) {
        HistoryService.instance.record(
          HistoryCategory.word,
          word,
          subtitle: _currentLanguage,
        );
      }
      return result;
    } catch (e) {
      debugPrint('History word lookup error: $e');
      return null;
    }
  }

  void clearSearch() {
    _searchResults = [];
    notifyListeners();
  }

  /// Wipe the current analysis: transcript, words, sentences,
  /// translations. Used by the analyze screen's Ctrl+Backspace shortcut.
  void clearResults() {
    _generation++;
    _isLoading = false;
    _analyzedWords = [];
    _sentences = {};
    _sentenceTexts = [];
    _analysisStats = const AnalysisStats();
    _sentenceTranslations.clear();
    _fullTranslation = '';
    _lastTranslatedText = '';
    _invalidateFilteredCache();
    _selectedWordIndex = -1;
    _selectedSentenceIndex = -1;
    _currentPage = 0;
    notifyListeners();
  }

  // --- Analysis Methods ---

  /// Surface-only card used when lookup has no entry (fresh install,
  /// unsupported language, or offline Wiktionary). Punctuation is not a
  /// word, so it never gets a card.
  static AnalyzedWord? fallbackWord(String surface, String sentence) {
    final word = surface.trim();
    if (word.isEmpty || !_wordLikeSurface.hasMatch(word)) return null;
    return AnalyzedWord(word: word, sentence: sentence);
  }

  /// Config fingerprint for the analysis cache: everything that can
  /// change the produced cards for a given text.
  String _analysisCacheKey(String text) {
    final terminators = appState?.sentenceTerminators.join('') ?? '';
    return [
      text.hashCode,
      text.length,
      _dictionaryVersion,
      _currentLanguage,
      _searchLimit,
      _showIchiMoe,
      _showWiktionary,
      _showKanji,
      _showEtymology,
      appState?.sentenceSplitEnabled ?? true,
      terminators.hashCode,
      appState?.wiktionaryLanguage ?? 'auto',
    ].join('|');
  }

  Future<void> analyzeText(String text) async {
    if (text.isEmpty) {
      clearResults();
      return;
    }

    _generation++;
    final generation = _generation;
    _isLoading = true;
    _analysisStats = AnalysisStats(totalCharacters: text.length);
    notifyListeners();

    try {
      // Same text + same config → restore instantly.
      final cacheKey = _analysisCacheKey(text);
      final cached = _analysisCache[cacheKey];
      if (cached != null) {
        // LRU refresh
        _analysisCache.remove(cacheKey);
        _analysisCache[cacheKey] = cached;
        _restoreAnalysis(cached);
        return;
      }

      // History is bookkeeping, not analysis: a write failure here
      // must never abort the actual tokenization/search pipeline.
      if (text.length < 50) {
        try {
          await addToHistory(text);
        } catch (e) {
          debugPrint('History write failed (non-fatal): $e');
        }
      }
      HistoryService.instance.record(
        HistoryCategory.analysis,
        text.length > 60 ? '${text.substring(0, 60)}…' : text,
        subtitle: text,
      );

      // Enrichment must match the script of the input, not only the
      // selector: pasting Chinese while Japanese is selected used to
      // attach Japanese readings to Chinese words here.
      final textLanguage = _tokenizerService.detectLanguage(text);
      final useWiktionary = !_yomichanLanguages.contains(textLanguage);

      // reset stale translations from a previous analysis
      _sentenceTranslations.clear();
      _fullTranslation = '';
      _lastTranslatedText = '';

      // Segment once; sentence boundaries come from the configured
      // terminator set (AppState), so Chinese/Japanese/custom splits
      // all flow through the same path.
      final splitOptions =
          appState?.sentenceSplitOptions ?? const SentenceSplitOptions();
      final sentences = await _tokenizerService.segment(
        text,
        options: splitOptions,
      );
      if (generation != _generation) return;

      _sentences = Tokenizer.surfaceToSentence(sentences);
      _sentenceTexts = [
        for (final s in sentences)
          if (s.text.trim().isNotEmpty) s.text,
      ];

      var totalWordTokens = 0;
      final uniqueSurfaces = <String>[];
      final seenSurfaces = <String>{};
      for (final sentence in sentences) {
        for (final token in sentence.tokens) {
          if (token.partOfSpeech == 'punctuation') continue;
          totalWordTokens++;
          final surface = token.surface.trim();
          if (surface.isEmpty ||
              seenSurfaces.contains(surface) ||
              RegExp(r'^\d+$').hasMatch(surface)) {
            continue;
          }
          seenSurfaces.add(surface);
          uniqueSurfaces.add(surface);
        }
      }

      _analyzedWords = [];
      _analysisStats = AnalysisStats(
        totalCharacters: text.length,
        totalSentences: _sentenceTexts.length,
        totalWordTokens: totalWordTokens,
        uniqueWords: uniqueSurfaces.length,
      );
      _invalidateFilteredCache();
      notifyListeners();

      // Cap the enrich budget on unique word surfaces (not raw
      // tokens), ordered by first appearance.
      final budgetSet = uniqueSurfaces.take(_searchLimit).toSet();
      final enrichedSurfaces = <String>{};

      // Enrich sentence by sentence: each finished sentence's cards
      // appear immediately, in document order.
      for (final sentence in sentences) {
        if (generation != _generation) return;

        // Unique surfaces of this sentence that still need a card.
        final pending = <String>[];
        for (final token in sentence.tokens) {
          final surface = token.surface.trim();
          if (surface.isEmpty ||
              !budgetSet.contains(surface) ||
              enrichedSurfaces.contains(surface) ||
              pending.contains(surface)) {
            continue;
          }
          pending.add(surface);
        }

        for (final surface in pending) {
          if (generation != _generation) return;
          AnalyzedWord? word;
          if (useWiktionary) {
            word = await _enrichViaWiktionary(
              surface,
              textLanguage,
              sentence: sentence.text,
            );
          } else {
            final result = await _yomichanService.enrichWord(
              surface,
              textLanguage,
              showIchiMoe: _showIchiMoe,
              showWiktionary: _showWiktionary,
              showKanji: _showKanji,
              showEtymology: _showEtymology,
            );
            word = result?.copyWith(sentence: sentence.text);
          }
          // On a fresh install the dictionary database is empty. Keep a
          // surface-only card so segmentation and lookup still visibly
          // work; it will gain definitions once a dictionary is imported
          // and the analysis is recomputed. Dictionary-backed languages
          // first try the online scrapers, so the cards carry real
          // definitions even with nothing installed.
          if (word == null && !useWiktionary) {
            word = await _fallback.lookup(
              surface,
              textLanguage,
              sentence: sentence.text,
              wiktionaryOverride: appState?.wiktionaryLanguage ?? 'auto',
            );
          }
          word ??= fallbackWord(surface, sentence.text);
          enrichedSurfaces.add(surface);
          if (word != null) {
            _analyzedWords.add(word);
            _analysisStats = _analysisStats.copyWith(
              analyzedWords: _analyzedWords.length,
            );
          }
        }
        if (pending.isNotEmpty) {
          _invalidateFilteredCache();
          notifyListeners();
          // Yield to the event loop so pending frames can paint.
          await Future<void>.delayed(Duration.zero);
        }
      }

      _analysisCache[cacheKey] = _AnalysisResult(
        words: List.of(_analyzedWords),
        sentences: Map.of(_sentences),
        sentenceTexts: List.of(_sentenceTexts),
        stats: _analysisStats,
      );
      while (_analysisCache.length > _analysisCacheLimit) {
        _analysisCache.remove(_analysisCache.keys.first);
      }

      // auto-translate when the setting is enabled
      if (appState?.autoTranslate ?? false) {
        await translateSentences();
      }
    } catch (e) {
      debugPrint('Analysis error: $e');
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  void _restoreAnalysis(_AnalysisResult result) {
    _analyzedWords = List.of(result.words);
    _sentences = Map.of(result.sentences);
    _sentenceTexts = List.of(result.sentenceTexts);
    _analysisStats = result.stats;
    _invalidateFilteredCache();
    _currentPage = 0;
    notifyListeners();
  }

  /// Build a synthetic dictionary entry from a fallback [card], so the
  /// popup dictionary can render a word with no local dictionary
  /// installed. Returns null when there are no definitions to show.
  DictionaryEntry? _entryFromAnalyzedWord(String query, AnalyzedWord? card) {
    if (card == null) return null;
    final defs = <String>[
      ...card.ichiMoeDefinitions,
      ...card.wiktionaryDefinitions,
      ...?card.mdbgData?.definitions,
      for (final d in card.localDefinitions)
        if (d['definition'] is String) d['definition'] as String,
    ].where((d) => d.trim().isNotEmpty).toList();
    if (defs.isEmpty) return null;
    return DictionaryEntry(
      dictionaryId: 0,
      term: query,
      reading: card.reading ?? '',
      definitions: defs,
      popularity: 0,
      termTags: [if (card.sourceDictionary != null) card.sourceDictionary!],
    );
  }

  /// Wiktionary enrichment for space-separated languages: one REST
  /// definitions call per word, results mapped to AnalyzedWord.
  Future<AnalyzedWord?> _enrichViaWiktionary(
    String word,
    String language, {
    String? sentence,
  }) {
    return _lookup.enrichViaWiktionary(
      word,
      language,
      override: appState?.wiktionaryLanguage ?? 'auto',
      sentence: sentence,
    );
  }

  // --- Dictionary Management ---

  Future<void> refreshDictionaries() async {
    final dicts = await _yomichanService.getDictionaries();
    final changed =
        dicts.length != _installedDictionaries.length ||
        dicts.any(
          (d) => !_installedDictionaries.any(
            (old) => old['id'] == d.id && old['title'] == d.title,
          ),
        );
    _installedDictionaries = dicts.map((d) => d.toMap()).toList();
    if (changed) invalidateDictionaryCaches();
    notifyListeners();
  }

  /// Call after any dictionary import/delete so tokenization matches
  /// and cached analyses are recomputed against the new data.
  void invalidateDictionaryCaches() {
    _dictionaryVersion++;
    _analysisCache.clear();
    _tokenizerService.clearCaches();
  }

  Future<void> importDictionary() async {
    // Implementation would use file picker
  }

  Future<void> deleteDictionary(int id) async {
    await _yomichanService.deleteDictionary(id);
    await refreshDictionaries();
  }

  // --- Action Methods ---

  Future<void> saveWord(String word) async {
    final sentence = _sentences[word];
    await _yomichanService.saveWord(word, sentence: sentence);
    HistoryService.instance.record(
      HistoryCategory.action,
      word,
      subtitle: 'save_word',
    );
    await refreshUserData();
  }

  Future<void> removeSavedWord(String word) async {
    await _yomichanService.removeSavedWord(word);
    HistoryService.instance.record(
      HistoryCategory.action,
      word,
      subtitle: 'remove_word',
    );
    await refreshUserData();
  }

  Future<void> addToHistory(String word) async {
    await _yomichanService.addToHistory(word);
    await refreshUserData();
  }

  Future<void> playAudio(String text) async {
    await _yomichanService.playAudio(text, _currentLanguage);
  }

  // --- User Data ---

  Future<void> refreshUserData() async {
    _savedWords = await _yomichanService.getSavedWords();
    _history = await _yomichanService.getHistory();
    _invalidateFilteredCache();
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_dictionaryChangeSubscription?.cancel() ?? Future.value());
    super.dispose();
  }

  Future<void> init() async {
    // Imports can happen from any screen. Listen once so an empty
    // first-run analysis can never survive a dictionary being added.
    _dictionaryChangeSubscription ??= dictionaryChangeStream.stream.listen((_) {
      invalidateDictionaryCaches();
      unawaited(refreshDictionaries());
    });
    _initError = null;
    _isReady = false;
    try {
      await _yomichanService.init();
      await refreshDictionaries();
      await refreshUserData();
      _isReady = true;
    } catch (e) {
      _initError = e.toString();
      debugPrint('AnalyzerProvider init error: $e');
    }
    notifyListeners();
  }

  /// Retry a failed initialization (e.g. after permissions are granted).
  Future<void> retryInit() => init();

  /// Restore persisted language preference into this provider
  void restoreLanguage(String lang) {
    _currentLanguage = lang;
    notifyListeners();
  }

  // --- Translation Methods ---

  /// Lazily build the translation service from app settings.
  Future<TranslationService> _ensureTranslationService() async {
    if (_translationService != null) return _translationService!;
    String? geminiKey;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('geminiApiKey') ?? '';
      if (raw.isNotEmpty) geminiKey = raw;
    } catch (_) {}
    _translationService = TranslationService(
      localService: LocalTranslationService(),
      geminiApiKey: geminiKey,
      provider:
          appState?.translationProvider ?? TranslationProvider.googleCloud,
    );
    return _translationService!;
  }

  /// UI language is the translation target; learning language the
  /// source. Falls back to 'en' for both.
  String get _targetLanguage => _uiLanguage();

  /// Public translation target (for section headers in the UI).
  String get translationTargetLanguage => _targetLanguage;

  String _uiLanguage() {
    final ui = appState?.language ?? 'en';
    return ui.isEmpty ? 'en' : ui;
  }

  /// Translate every analyzed sentence. Results populate
  /// [getSentenceTranslation]; the full text translation joins
  /// them.
  Future<void> translateSentences() async {
    if (_sentenceTexts.isEmpty) return;
    final text = _sentenceTexts.join('\n\n');
    if (text == _lastTranslatedText && _sentenceTranslations.isNotEmpty) {
      return; // already translated this text
    }
    _isTranslating = true;
    notifyListeners();

    try {
      final service = await _ensureTranslationService();
      final result = await service.translate(
        TranslationRequest(
          sourceText: text,
          sourceLanguage: _currentLanguage,
          targetLanguage: _targetLanguage,
        ),
      );
      final full = result.fullTranslation.trim();
      if (full.isNotEmpty) {
        // Split full translation back onto sentences: the
        // service receives sentences joined with blank lines and
        // most engines keep the block structure.
        final blocks = full
            .split(RegExp(r'\n\s*\n'))
            .where((b) => b.trim().isNotEmpty)
            .toList();
        if (blocks.length == _sentenceTexts.length) {
          for (var i = 0; i < _sentenceTexts.length; i++) {
            _sentenceTranslations[_sentenceTexts[i]] = blocks[i].trim();
          }
        }
        _fullTranslation = full;
        _lastTranslatedText = text;
      }
    } catch (e) {
      debugPrint('Sentence translation error: $e');
    } finally {
      _isTranslating = false;
      notifyListeners();
    }
  }

  /// Translation for one analyzed sentence ('' until translated).
  String getSentenceTranslation(String sentence) {
    return _sentenceTranslations[sentence] ?? '';
  }

  /// Full-text translation ('' until translated).
  String getFullTranslation() {
    return _fullTranslation;
  }

  bool get isTranslating => _isTranslating;

  /// Test hook: inject sentence map without running analysis.
  @visibleForTesting
  void testSetSentences(Map<String, String> sentences) {
    _sentences = sentences;
    _sentenceTexts = sentences.values.toSet().toList();
    _analysisStats = _analysisStats.copyWith(
      totalSentences: _sentenceTexts.length,
    );
  }

  /// Test hook: inject analyzed words without running analysis.
  @visibleForTesting
  void testSetAnalyzedWords(List<AnalyzedWord> words) {
    _analyzedWords = words;
    _analysisStats = _analysisStats.copyWith(
      analyzedWords: words.length,
      uniqueWords: words.map((w) => w.word).toSet().length,
    );
    _invalidateFilteredCache();
  }

  // --- Filter, Sort, Group Enums ---
}

class WordFilter {
  int? minFrequency;
  int? maxFrequency;
  bool? hasDefinition;
  bool? hasReading;
  bool? hasKanji;
  bool? isSaved;
  String? query;
  Set<int>? frequencyBands;

  WordFilter({
    this.minFrequency,
    this.maxFrequency,
    this.hasDefinition,
    this.hasReading,
    this.hasKanji,
    this.isSaved,
    this.query,
    this.frequencyBands,
  });

  WordFilter copyWith({
    int? minFrequency,
    int? maxFrequency,
    bool? hasDefinition,
    bool? hasReading,
    bool? hasKanji,
    bool? isSaved,
    String? query,
    Set<int>? frequencyBands,
  }) {
    return WordFilter(
      minFrequency: minFrequency ?? this.minFrequency,
      maxFrequency: maxFrequency ?? this.maxFrequency,
      hasDefinition: hasDefinition ?? this.hasDefinition,
      hasReading: hasReading ?? this.hasReading,
      hasKanji: hasKanji ?? this.hasKanji,
      isSaved: isSaved ?? this.isSaved,
      query: query ?? this.query,
      frequencyBands: frequencyBands ?? this.frequencyBands,
    );
  }

  bool get hasActiveFilters =>
      minFrequency != null ||
      maxFrequency != null ||
      hasDefinition != null ||
      hasReading != null ||
      hasKanji != null ||
      isSaved != null ||
      (query?.isNotEmpty ?? false) ||
      (frequencyBands?.isNotEmpty ?? false);

  int get activeFilterCount {
    int count = 0;
    if (minFrequency != null) count++;
    if (maxFrequency != null) count++;
    if (hasDefinition != null) count++;
    if (hasReading != null) count++;
    if (hasKanji != null) count++;
    if (isSaved != null) count++;
    if (query?.isNotEmpty ?? false) count++;
    if (frequencyBands?.isNotEmpty ?? false) count++;
    return count;
  }
}

enum WordSortBy {
  word,
  frequency,
  reading,
  kanjiCount,
  definitionCount,
  wordLength,
}

enum WordGroupBy {
  none,
  frequencyBand,
  firstChar,
  kanjiCount,
  hasReading,
  hasDefinition,
}
