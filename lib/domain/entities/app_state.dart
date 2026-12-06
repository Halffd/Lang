import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lang_core/lang_core.dart' show SentenceSplitOptions;
import '../../core/services/storage_service.dart';
import 'yomitan_options.dart';
import 'anki_note_types.dart';
import 'dictionary_display_options.dart';
import 'font_settings.dart';
import 'font_zoom.dart';
import 'popup_dictionary_config.dart';
import '../../data/repositories/translation_service.dart';
import 'translation_model.dart';

/// What the clipboard monitor does with detected text.
enum ClipboardAutoSearchMode {
  /// record to activity history only, never search
  historyOnly,

  /// record and automatically run a dictionary search
  autoSearch,

  /// disabled entirely
  off,
}

/// Maps a raw locale code (e.g. `en_US`, `pt-BR`, `zh-Hant`) to the app
/// language code we actually support. zh-Hant maps to zh (the only Chinese
/// translation); anything else we have no UI translation for becomes 'en'
/// [default] instead of the old hardcoded 'ja'.
String? normalizeLanguageCode(String? raw) {
  if (raw == null) return null;
  final languageCode = raw.split(RegExp('[-_]')).first.toLowerCase();
  return switch (languageCode) {
    'ja' => 'ja',
    'zh' => 'zh',
    'es' => 'es',
    'en' => 'en',
    _ => null,
  };
}

class AppState extends ChangeNotifier {
  final StorageService _storageService;

  // App settings
  bool _clipboardMonitor = false;
  String _language = 'ja';
  String _learningLanguage = 'ja';
  YomitanOptions? _yomitanOptions;
  AnkiNoteTypes? _ankiNoteTypes;
  DictionaryDisplayOptions? _dictionaryDisplayOptions;
  bool _darkMode = false;
  ThemeMode _themeMode = ThemeMode.system; // Default to system theme
  bool _showParticles = true;
  bool _showKanji = true;
  int _minFrequency = -1;
  bool _autoHideNavigation = true;
  double _zoomLevel = 1.0; // Default zoom level
  double _fontSizeMultiplier = 1.0; // Default font size multiplier
  double _fontZoomStep =
      FontZoom.defaultStep; // zoom change per ctrl+scroll notch
  FontSettings _fontSettings = const FontSettings();
  bool _defaultFlexMode = false;
  int _defaultScreenIndex = 0; // Default to 0 (Search screen)
  List<String> _etymologyLanguages = [
    'en',
    'zh',
    'ja',
  ]; // Default languages for etymology

  // Search state
  String _currentQuery = '';
  List<String> _searchHistory = [];
  String _currentProfile = 'Default';

  // Saved words
  List<String> _savedWords = [];
  Map<String, dynamic> _savedWordsDetails = {};

  // Favorite words
  List<String> _favoriteWords = [];

  // Anki words
  List<String> _ankiWords = [];

  // AnkiConnect
  String _ankiConnectUrl = 'http://127.0.0.1:8765';
  bool _ankiConnectEnabled = false;
  String _ankiConnectModel = 'Basic';
  bool _ankiSyncOnSave = false;

  // WhisperSubs transcription server (video tab "WhisperSubs" action)
  String _whisperSubsUrl = '';
  String _whisperSubsApiKey = '';

  // Cross-tab handoff (ephemeral, never persisted): the WhisperSubs
  // browse tab asks the reader to switch to the video tab and hands
  // the video tab a source to load.
  final readerTabRequest = ValueNotifier<int?>(null);
  final videoLoadRequest = ValueNotifier<Map<String, dynamic>?>(null);
  final videoNavRequest = ValueNotifier<bool?>(null);

  /// The device locale's language component, read from the platform
  /// dispatcher. Only used for the very first launch, when no stored
  /// preference exists yet — the user can change it in settings afterwards
  /// and is never overridden again.
  ///
  /// Uses [PlatformDispatcher.instance] (dart:ui) rather than
  /// `WidgetsBinding.instance.platformDispatcher`: it is the same dispatcher
  /// in a real app, but also works before the framework binding exists
  /// (headless environments, pure-Dart tests), where `WidgetsBinding.instance`
  /// throws and would abort the whole settings load.
  static String? _systemLocaleCode() {
    final locale = PlatformDispatcher.instance.locale;
    return "${locale.languageCode}${locale.countryCode != null ? '_${locale.countryCode}' : ''}";
  }

  AppState(this._storageService) {
    _loadSettings();
    Future.microtask(() => _loadSavedWords());
    _loadFavoriteWords();
    _loadAnkiWords();
    _loadDeletedWords();
  }

  // Getters
  bool get clipboardMonitor => _clipboardMonitor;
  String get language => _language;
  String get learningLanguage => _learningLanguage;
  YomitanOptions get yomitanOptions =>
      _yomitanOptions ??= YomitanOptions.deserialize(
        _storageService.getStringSync('yomitan_options'),
      );
  AnkiNoteTypes get ankiNoteTypes =>
      _ankiNoteTypes ??= AnkiNoteTypes.deserialize(
        _storageService.getStringSync('anki_note_types'),
      );
  DictionaryDisplayOptions get dictionaryDisplayOptions =>
      _dictionaryDisplayOptions ??= DictionaryDisplayOptions.deserialize(
        _storageService.getStringSync('dictionary_display_options'),
      );
  bool get darkMode => _darkMode;
  ThemeMode get themeMode => _themeMode;
  bool get showParticles => _showParticles;
  bool get showKanji => _showKanji;
  int get minFrequency => _minFrequency;
  bool get autoHideNavigation => _autoHideNavigation;
  bool get defaultFlexMode => _defaultFlexMode;
  double get zoomLevel => _zoomLevel;
  double get fontSizeMultiplier => _fontSizeMultiplier;

  /// Zoom change applied per ctrl+scroll notch (configurable in settings).
  double get fontZoomStep => _fontZoomStep;
  FontSettings get fontSettings => _fontSettings;
  String get currentQuery => _currentQuery;
  List<String> get searchHistory => _searchHistory;
  String get currentProfile => _currentProfile;
  List<String> get savedWords => _savedWords;
  Map<String, dynamic> get savedWordsDetails => _savedWordsDetails;
  List<String> get favoriteWords => _favoriteWords;
  List<String> get ankiWords => _ankiWords;
  String get ankiConnectUrl => _ankiConnectUrl;
  String get whisperSubsUrl => _whisperSubsUrl;
  String get whisperSubsApiKey => _whisperSubsApiKey;
  bool get ankiConnectEnabled => _ankiConnectEnabled;
  String get ankiConnectModel => _ankiConnectModel;
  bool get ankiSyncOnSave => _ankiSyncOnSave;
  List<String> get etymologyLanguages => _etymologyLanguages;
  bool get autoTranslate => _autoTranslate;
  List<String> get ankiDecks => _ankiDecks;
  String get currentAnkiDeck => _currentAnkiDeck;
  List<String> get profiles => _profiles;
  bool get clipboardAutoDetect => _clipboardAutoDetect;
  ClipboardAutoSearchMode get clipboardAutoSearchMode =>
      _clipboardAutoSearchMode;
  bool get clipboardAutoSearchFocusedOnly => _clipboardAutoSearchFocusedOnly;
  String get clipboardAutoSearchRegex => _clipboardAutoSearchRegex;
  bool get forvoAudioEnabled => _forvoAudioEnabled;
  String get forvoApiKey => _forvoApiKey;
  String get ocrApiKey => _ocrApiKey;
  String get ocrApiEndpoint => _ocrApiEndpoint;
  String get ocrEngine => _ocrEngine;
  String get speechEngine => _speechEngine;
  String get speechModelSize => _speechModelSize;
  int get speechSensitivity => _speechSensitivity;
  bool get speechAutoTranslate => _speechAutoTranslate;
  bool get speechSideBySide => _speechSideBySide;
  String get speechLanguage => _speechLanguage;
  String get sttType => _sttType;
  String get sttApiUrl => _sttApiUrl;
  String get sttApiKey => _sttApiKey;
  List<String> get pinnedSpeechLanguages => _pinnedSpeechLanguages;
  bool get speechTtsReadback => _speechTtsReadback;
  bool get speechFadeOut => _speechFadeOut;
  bool get speechAutoCards => _speechAutoCards;
  double get speechTextScale => _speechTextScale;
  bool get speechImmersive => _speechImmersive;
  bool get speechShowTimestamps => _speechShowTimestamps;
  String get speechCaptureDevice => _speechCaptureDevice;
  bool get speechDebugLogging => _speechDebugLogging;

  /// Show furigana/pinyin ruby over the transcript (on by default).
  /// Derived from the reading style so there is one source of truth:
  /// 'off' hides the annotations, anything else shows them.
  bool get speechRuby => _readingStyle != 'off';

  /// Character-group/regex filter applied to what the transcript
  /// displays and what "copy all" puts on the clipboard.
  String get speechTextFilter => _speechTextFilter;
  PopupDictionaryConfig get popupDictionaryConfig =>
      _popupDictionaryConfig ??= PopupDictionaryConfig.deserialize(
        _storageService.getStringSync('popup_dictionary_config'),
      );
  bool get screenshotAutoOcr => _screenshotAutoOcr;
  bool get screenshotAutoTranslate => _screenshotAutoTranslate;
  String get ocrLanguage => _ocrLanguage;
  bool get screenshotCopyOcrText => _screenshotCopyOcrText;
  bool get screenshotCopyImage => _screenshotCopyImage;
  int get screenshotAutoIntervalMin => _screenshotAutoIntervalSec ~/ 60;

  /// Auto-capture interval in seconds (0 = off). Seconds are the stored
  /// unit so sub-minute captures are possible.
  int get screenshotAutoIntervalSec => _screenshotAutoIntervalSec;

  /// Whether auto capture reads the saved region instead of the whole
  /// screen. The region is the one picked for "Previous region".
  bool get screenshotAutoUseRegion => _screenshotAutoUseRegion;

  /// The directory screenshots are written to. Empty means the app's
  /// own documents folder.
  String get screenshotDirectory => _screenshotDirectory;
  bool get liveOcrEnabled => _liveOcrEnabled;
  int get liveOcrIntervalSec => _liveOcrIntervalSec;
  int get liveOcrRequiredRepeats => _liveOcrRequiredRepeats;
  bool get liveOcrShowTranslation => _liveOcrShowTranslation;
  bool get liveOcrUseFullscreen => _liveOcrUseFullscreen;
  bool get autoConvertInput => _autoConvertInput;
  int get defaultScreenIndex => _defaultScreenIndex;
  bool get autoPasteReader => _autoPasteReader;
  bool get showWiktionary => _showWiktionary;
  bool get showInlineDefinitions => _showInlineDefinitions;
  bool get showHoverDefinitions => _showHoverDefinitions;
  bool get useLocalTranslation => _useLocalTranslation;
  TranslationProvider get translationProvider => _translationProvider;

  // Popup settings
  double get hoverPopupSize => _hoverPopupSize;
  int get hoverPopupDelay => _hoverPopupDelay;
  String get hoverPopupModifier => _hoverPopupModifier;
  List<String> get hoverPopupLanguages => _hoverPopupLanguages;

  // Profile activation
  String get profileActivationScreen => _profileActivationScreen;
  String get profileActivationApp => _profileActivationApp;

  // Expose storage service for mixins
  StorageService get storageService => _storageService;

  bool _autoTranslate = false;
  List<String> _ankiDecks = ['Default'];
  String _currentAnkiDeck = 'Default';
  bool _clipboardAutoDetect = false;
  // what the clipboard monitor does with detected text
  ClipboardAutoSearchMode _clipboardAutoSearchMode =
      ClipboardAutoSearchMode.historyOnly;
  // auto-search only when an app window has focus
  bool _clipboardAutoSearchFocusedOnly = false;
  // optional custom regex; clipboard text must match to trigger search
  String _clipboardAutoSearchRegex = '';
  bool _forvoAudioEnabled = false;
  String _forvoApiKey = '';
  // OCR.space-compatible API key for the api OCR engine
  String _ocrApiKey = '';
  // endpoint override for the api OCR engine (empty = ocr.space)
  String _ocrApiEndpoint = '';
  // preferred OCR engine (ocr engine name; empty = mlKit default)
  String _ocrEngine = '';
  // speech-to-text settings
  String _speechEngine = 'whisper'; // whisper | parakeet
  String _speechModelSize = 'base'; // tiny/base/small/...
  int _speechSensitivity = 3; // 1-5 beam size
  bool _speechAutoTranslate = false;
  bool _speechSideBySide = false;
  String _speechLanguage = 'auto'; // whisper language code
  String _sttType = 'local'; // local (whisper/parakeet) | api
  String _sttApiUrl = '';
  String _sttApiKey = '';
  List<String> _pinnedSpeechLanguages = []; // starred language codes
  bool _speechTtsReadback = false; // TTS speaks finalized segments
  bool _speechFadeOut = false; // fade old transcript rows
  bool _speechAutoCards = true; // auto word-card generation per segment
  double _speechTextScale = 1.5; // transcript font multiplier (1..3)
  bool _speechImmersive = false; // transcript-only fullscreen view
  bool _speechShowTimestamps = true; // per-segment elapsed + uptime clock
  String _speechCaptureDevice = ''; // pactl source id; empty = system default
  bool _speechDebugLogging = false; // verbose speech pipeline log
  String _speechTextFilter = ''; // regex; segments not matching are hidden
  PopupDictionaryConfig? _popupDictionaryConfig;
  // screenshot settings (ocr screen screenshot tab)
  bool _screenshotAutoOcr = false;
  bool _screenshotAutoTranslate = false;
  // OCR source language; empty = follow the app learning language
  String _ocrLanguage = '';
  bool _screenshotCopyOcrText = false;
  bool _screenshotCopyImage = false;
  int _screenshotAutoIntervalSec = 0; // 0 = off, seconds otherwise
  bool _screenshotAutoUseRegion = false;
  // where screenshots are written; empty = the app documents folder
  String _screenshotDirectory = '';
  // live OCR (continuous screen capture -> OCR -> translation overlay)
  bool _liveOcrEnabled = false;
  int _liveOcrIntervalSec = 2; // seconds between capture attempts
  int _liveOcrRequiredRepeats = 2; // identical reads before translating
  bool _liveOcrShowTranslation = true; // show the translation in the overlay
  bool _liveOcrUseFullscreen = false; // read the whole screen, not the region
  bool _autoConvertInput = true; // Default to auto-convert letters to Japanese
  List<String> _profiles = ['Default'];
  bool _autoPasteReader = false; // Auto-paste from clipboard in reader mode
  bool _showWiktionary = true; // Show Wiktionary definitions by default
  bool _showInlineDefinitions = true; // Show definition text below each word
  bool _showHoverDefinitions = true; // Show definition popup on hover
  bool _useLocalTranslation = false; // Use on-device ML Kit translation
  TranslationProvider _translationProvider = TranslationProvider.googleCloud;

  // Popup settings
  double _hoverPopupSize = 1.0; // 1.0 = normal, 0.5 = half, 2.0 = double
  int _hoverPopupDelay = 300; // ms before showing popup
  String _hoverPopupModifier = 'none'; // 'none', 'ctrl', 'shift', 'alt'
  List<String> _hoverPopupLanguages = []; // empty = all languages

  // Layout settings
  String _layoutMode = 'auto'; // auto/mobile/tablet/desktop
  double _paddingScale = 1.0;
  double _marginScale = 1.0;
  double _borderRadiusScale = 1.0;
  double _borderWidthScale = 1.0;

  // Video player customization (jidoujisho port)
  double _videoPlaybackSpeed = 1.0; // 0.25 - 2.0
  double _videoSubtitleScale = 1.0; // 0.5 - 2.5, on top of the UI font scale
  int _videoSubtitleOffsetMs = 0; // shift subs later when positive

  // Reading display (furigana/pinyin above words; coloring)
  String _readingStyle = 'auto'; // off | furigana | pinyin | auto
  bool _wordColoringEnabled = false;

  // Textbox height cap as a fraction of viewport height (0.1–1.0).
  double _inputMaxHeightFraction = 0.5;

  // Analyse tab: words per page before pagination. 0 = unlimited.
  int _analysisPageLines = 100;
  int _analysisPageChars = 0; // 0 = unlimited chars per page

  // Document-store backend: 'sqlite' | 'files'. Applies to the clipboard
  // manager, history, saved words and screenshot registry payloads; the
  // dictionary databases are always SQLite. The setting itself stays in
  // SharedPreferences so the backend choice is readable before any
  // store loads.
  String _storageBackend = 'sqlite';

  // Wiktionary lookup language for space-separated languages: 'auto'
  // follows the detected text language, or an explicit subdomain code
  // ('en', 'ru', 'el', ...).
  String _wiktionaryLanguage = 'auto';

  // Analyse-tab sentence segmentation: whether the analyzer groups
  // word cards under sentences at all, and which characters end a
  // sentence. Disabled = one group with the whole text.
  bool _sentenceSplitEnabled = true;
  List<String> _sentenceTerminators = SentenceSplitOptions.defaultTerminators;

  // Analyse tab word-card display mode:
  // compact | normal | full | onlyWord | onlyReading | onlyWordReading |
  // onlyWordDefinition
  String _cardDisplayMode = 'compact';

  // Analyse tab card filters (word-class / state based).
  bool _filterHideParticles = false;
  bool _filterHideKnownWords = false;
  bool _filterHideKana = false;

  // Video tab recents (jidoujisho-style watch tracking)
  List<Map<String, dynamic>> _recentVideos = [];
  List<Map<String, dynamic>> _recentSubtitles = [];

  // Profile activation
  String _profileActivationScreen =
      'all'; // 'all', 'search', 'reader', 'srs', 'browser'
  String _profileActivationApp = 'default'; // 'default', 'srs', 'browser'

  // Setters with persistence

  void setClipboardMonitor(bool value) {
    _clipboardMonitor = value;
    _storageService.setBool('clipboard_monitor', value);
    notifyListeners();
  }

  void setLanguage(String value) {
    _language = value;
    _storageService.setString('language', value);
    notifyListeners();
  }

  void setLearningLanguage(String value) {
    _learningLanguage = value;
    _storageService.setString('learning_language', value);
    notifyListeners();
  }

  void setYomitanOptions(YomitanOptions options) {
    _yomitanOptions = options;
    _storageService.setString('yomitan_options', options.serialize());
    notifyListeners();
  }

  void setAnkiNoteTypes(AnkiNoteTypes types) {
    _ankiNoteTypes = types;
    _storageService.setString('anki_note_types', types.serialize());
    notifyListeners();
  }

  void setDictionaryDisplayOptions(DictionaryDisplayOptions options) {
    _dictionaryDisplayOptions = options;
    _storageService.setString(
      'dictionary_display_options',
      options.serialize(),
    );
    notifyListeners();
  }

  void setDarkMode(bool value) {
    _darkMode = value;
    _storageService.setBool('dark_mode', value);
    notifyListeners();
  }

  /// Finite, in-range double or [fallback]. `double.clamp` alone keeps
  /// NaN, which still crashes Slider assertions.
  static double _sanitizeDouble(
    double? value,
    double fallback,
    double min,
    double max,
  ) {
    if (value == null || value.isNaN || value.isInfinite) return fallback;
    return value.clamp(min, max);
  }

  ThemeMode? _parseThemeMode(String? themeModeString) {
    if (themeModeString == null) return null;

    switch (themeModeString) {
      case 'ThemeMode.light':
        return ThemeMode.light;
      case 'ThemeMode.dark':
        return ThemeMode.dark;
      case 'ThemeMode.system':
        return ThemeMode.system;
      default:
        return null;
    }
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    // Save as string since ThemeMode isn't directly supported by shared preferences
    _storageService.setString('theme_mode', mode.toString());
    notifyListeners();
  }

  void setShowParticles(bool value) {
    _showParticles = value;
    _storageService.setBool('show_particles', value);
    notifyListeners();
  }

  void setShowKanji(bool value) {
    _showKanji = value;
    _storageService.setBool('show_kanji', value);
    notifyListeners();
  }

  void setMinFrequency(int value) {
    _minFrequency = value;
    _storageService.setInt('min_frequency', value);
    notifyListeners();
  }

  void setAutoHideNavigation(bool value) {
    _autoHideNavigation = value;
    _storageService.setBool('auto_hide_navigation', value);
    notifyListeners();
  }

  void setDefaultFlexMode(bool value) {
    _defaultFlexMode = value;
    _storageService.setBool('default_flex_mode', value);
    notifyListeners();
  }

  void setZoomLevel(double zoom) {
    // Limit zoom between 0.5 and 3.0; reject NaN as well.
    _zoomLevel = _sanitizeDouble(zoom, 1.0, 0.5, 3.0);
    _storageService.setDouble('zoom_level', _zoomLevel);
    notifyListeners();
  }

  void setFontSizeMultiplier(double multiplier) {
    // Limit font size between 0.8 and 2.5 (covers the 1.75x preset)
    _fontSizeMultiplier = _sanitizeDouble(
      multiplier,
      1.0,
      FontZoom.minMultiplier,
      FontZoom.maxMultiplier,
    );
    _storageService.setDouble('font_size_multiplier', _fontSizeMultiplier);
    notifyListeners();
  }

  /// Zoom step per ctrl+scroll notch, clamped to a usable range.
  void setFontZoomStep(double step) {
    _fontZoomStep = _sanitizeDouble(
      step,
      FontZoom.defaultStep,
      FontZoom.minStep,
      FontZoom.maxStep,
    );
    _storageService.setDouble('font_zoom_step', _fontZoomStep);
    notifyListeners();
  }

  /// Snap the global text zoom to one of the presets (0.8/1.0/1.25/1.5/1.75/2.0).
  void setFontZoomPreset(double multiplier) =>
      setFontSizeMultiplier(multiplier);

  /// Per-item-group font multipliers (headers, sentences,
  /// translations, words, kanji, ui).
  void setFontSettings(FontSettings settings) {
    _fontSettings = settings;
    _storageService.setString('font_settings', settings.serialize());
    notifyListeners();
  }

  /// Update one group multiplier, keeping the others.
  void setFontGroup(String group, double multiplier) {
    setFontSettings(
      _fontSettings.copyWith(
        headers: group == 'headers' ? multiplier : null,
        sentences: group == 'sentences' ? multiplier : null,
        translations: group == 'translations' ? multiplier : null,
        words: group == 'words' ? multiplier : null,
        kanji: group == 'kanji' ? multiplier : null,
        ui: group == 'ui' ? multiplier : null,
      ),
    );
  }

  void setCurrentProfile(String value) {
    _currentProfile = value;
    _storageService.setString('current_profile', value);
    notifyListeners();
  }

  void setCurrentQuery(String value) {
    _currentQuery = value;
    notifyListeners();
  }

  void setEtymologyLanguages(List<String> languages) {
    _etymologyLanguages = languages;
    _storageService.setStringList('etymology_languages', languages);
    notifyListeners();
  }

  void setAutoTranslate(bool value) {
    _autoTranslate = value;
    _storageService.setBool('auto_translate', value);
    notifyListeners();
  }

  void setAnkiDecks(List<String> decks) {
    _ankiDecks = decks;
    _storageService.setStringList('anki_decks', decks);
    notifyListeners();
  }

  void setCurrentAnkiDeck(String deckName) {
    _currentAnkiDeck = deckName;
    _storageService.setString('current_anki_deck', deckName);
    notifyListeners();
  }

  void addAnkiDeck(String deckName) {
    if (!_ankiDecks.contains(deckName)) {
      _ankiDecks.add(deckName);
      _storageService.setStringList('anki_decks', _ankiDecks);
      notifyListeners();
    }
  }

  void removeAnkiDeck(String deckName) {
    if (_ankiDecks.length > 1 && _ankiDecks.contains(deckName)) {
      // Don't remove last deck
      _ankiDecks.remove(deckName);
      if (_currentAnkiDeck == deckName) {
        _currentAnkiDeck = _ankiDecks.first; // Switch to first deck
        _storageService.setString('current_anki_deck', _currentAnkiDeck);
      }
      _storageService.setStringList('anki_decks', _ankiDecks);
      notifyListeners();
    }
  }

  void setAnkiConnectUrl(String value) {
    _ankiConnectUrl = value;
    _storageService.setString('anki_connect_url', value);
    notifyListeners();
  }

  void setWhisperSubsUrl(String value) {
    _whisperSubsUrl = value;
    _storageService.setString('whisper_subs_url', value);
    notifyListeners();
  }

  void setWhisperSubsApiKey(String value) {
    _whisperSubsApiKey = value;
    _storageService.setString('whisper_subs_api_key', value);
    notifyListeners();
  }

  void setAnkiConnectEnabled(bool value) {
    _ankiConnectEnabled = value;
    _storageService.setBool('anki_connect_enabled', value);
    notifyListeners();
  }

  void setAnkiConnectModel(String value) {
    _ankiConnectModel = value;
    _storageService.setString('anki_connect_model', value);
    notifyListeners();
  }

  void setAnkiSyncOnSave(bool value) {
    _ankiSyncOnSave = value;
    _storageService.setBool('anki_sync_on_save', value);
    notifyListeners();
  }

  // Profile management
  void setProfiles(List<String> profiles) {
    _profiles = profiles;
    _storageService.setStringList('profiles', profiles);
    notifyListeners();
  }

  void addProfile(String profileName) {
    if (!_profiles.contains(profileName)) {
      _profiles.add(profileName);
      _storageService.setStringList('profiles', _profiles);
      notifyListeners();
    }
  }

  void removeProfile(String profileName) {
    if (_profiles.length > 1 && _profiles.contains(profileName)) {
      // Don't remove last profile
      _profiles.remove(profileName);
      if (_currentProfile == profileName) {
        _currentProfile = _profiles.first; // Switch to first profile
        _storageService.setString('current_profile', _currentProfile);
      }
      _storageService.setStringList('profiles', _profiles);
      notifyListeners();
    }
  }

  void setClipboardAutoDetect(bool value) {
    _clipboardAutoDetect = value;
    _storageService.setBool('clipboard_auto_detect', value);
    notifyListeners();
  }

  void setClipboardAutoSearchMode(ClipboardAutoSearchMode value) {
    _clipboardAutoSearchMode = value;
    _storageService.setString('clipboard_auto_search_mode', value.name);
    notifyListeners();
  }

  void setClipboardAutoSearchFocusedOnly(bool value) {
    _clipboardAutoSearchFocusedOnly = value;
    _storageService.setBool('clipboard_auto_search_focused_only', value);
    notifyListeners();
  }

  void setClipboardAutoSearchRegex(String value) {
    _clipboardAutoSearchRegex = value;
    _storageService.setString('clipboard_auto_search_regex', value);
    notifyListeners();
  }

  void setForvoAudioEnabled(bool value) {
    _forvoAudioEnabled = value;
    _storageService.setBool('forvo_audio_enabled', value);
    notifyListeners();
  }

  void setForvoApiKey(String value) {
    _forvoApiKey = value;
    _storageService.setString('forvo_api_key', value);
    notifyListeners();
  }

  void setOcrApiKey(String value) {
    _ocrApiKey = value;
    _storageService.setString('ocr_api_key', value);
    notifyListeners();
  }

  void setOcrApiEndpoint(String value) {
    _ocrApiEndpoint = value;
    _storageService.setString('ocr_api_endpoint', value);
    notifyListeners();
  }

  void setOcrEngine(String value) {
    _ocrEngine = value;
    _storageService.setString('ocr_engine', value);
    notifyListeners();
  }

  void setSpeechEngine(String value) {
    if (value != 'whisper' && value != 'parakeet') return;
    _speechEngine = value;
    _storageService.setString('speech_engine', value);
    notifyListeners();
  }

  void setSpeechModelSize(String value) {
    _speechModelSize = value;
    _storageService.setString('speech_model_size', value);
    notifyListeners();
  }

  void setSpeechSensitivity(int value) {
    _speechSensitivity = value.clamp(1, 5);
    _storageService.setInt('speech_sensitivity', _speechSensitivity);
    notifyListeners();
  }

  void setSpeechAutoTranslate(bool value) {
    _speechAutoTranslate = value;
    _storageService.setBool('speech_auto_translate', value);
    notifyListeners();
  }

  void setSpeechSideBySide(bool value) {
    _speechSideBySide = value;
    _storageService.setBool('speech_side_by_side', value);
    notifyListeners();
  }

  void setSpeechRuby(bool value) {
    setReadingStyle(value ? 'auto' : 'off');
  }

  void setSpeechTextFilter(String value) {
    _speechTextFilter = value;
    _storageService.setString('speech_text_filter', value);
    notifyListeners();
  }

  /// The compiled [speechTextFilter], or null when it is empty or
  /// invalid (an invalid user regex must not hide everything).
  RegExp? get speechTextFilterRegExp {
    final pattern = _speechTextFilter.trim();
    if (pattern.isEmpty) return null;
    try {
      return RegExp(pattern);
    } catch (_) {
      return null;
    }
  }

  void setPopupDictionaryConfig(PopupDictionaryConfig config) {
    _popupDictionaryConfig = config;
    _storageService.setString('popup_dictionary_config', config.serialize());
    notifyListeners();
  }

  void setSpeechLanguage(String value) {
    _speechLanguage = value.isEmpty ? 'auto' : value;
    _storageService.setString('speech_language', _speechLanguage);
    notifyListeners();
  }

  /// STT engine family: 'local' (whisper.cpp / parakeet binary) or
  /// 'api' (OpenAI-compatible endpoint).
  void setSttType(String value) {
    _sttType = value == 'api' ? 'api' : 'local';
    _storageService.setString('stt_type', _sttType);
    notifyListeners();
  }

  void setSttApiUrl(String value) {
    _sttApiUrl = value;
    _storageService.setString('stt_api_url', value);
    notifyListeners();
  }

  void setSttApiKey(String value) {
    _sttApiKey = value;
    _storageService.setString('stt_api_key', value);
    notifyListeners();
  }

  /// Pin / unpin a speech language code (starred list, mimiuchi-style).
  void togglePinnedSpeechLanguage(String code) {
    final pins = [..._pinnedSpeechLanguages];
    if (pins.contains(code)) {
      pins.remove(code);
    } else {
      pins.add(code);
      pins.sort();
    }
    _pinnedSpeechLanguages = pins;
    _storageService.setStringList('pinned_speech_languages', pins);
    notifyListeners();
  }

  /// TTS reads finalized transcript segments aloud.
  void setSpeechTtsReadback(bool value) {
    _speechTtsReadback = value;
    _storageService.setBool('speech_tts_readback', value);
    notifyListeners();
  }

  /// Fade out old transcript rows after new ones arrive (mimiuchi
  /// style).
  void setSpeechFadeOut(bool value) {
    _speechFadeOut = value;
    _storageService.setBool('speech_fade_out', value);
    notifyListeners();
  }

  /// Auto word-card generation for finalized speech segments.
  void setSpeechAutoCards(bool value) {
    _speechAutoCards = value;
    _storageService.setBool('speech_auto_cards', value);
    notifyListeners();
  }

  /// Transcript font multiplier for the speech tab (0.8..3.0).
  void setSpeechTextScale(double value) {
    _speechTextScale = value.clamp(0.8, 3.0);
    _storageService.setDouble('speech_text_scale', _speechTextScale);
    notifyListeners();
  }

  /// Transcript-only fullscreen view (mimiuchi live-log style).
  void setSpeechImmersive(bool value) {
    _speechImmersive = value;
    _storageService.setBool('speech_immersive', value);
    notifyListeners();
  }

  /// Per-segment timestamps: elapsed session time + wall clock (uptime).
  void setSpeechShowTimestamps(bool value) {
    _speechShowTimestamps = value;
    _storageService.setBool('speech_show_timestamps', value);
    notifyListeners();
  }

  /// The capture source used for speech recording.
  ///
  /// Empty means "system default" (whatever `parecord` picks), which is
  /// the microphone. A pactl source id selects a specific device or a
  /// sink monitor, which captures another application's playback.
  /// `'auto'` (see SpeechService.autoDeviceId) hands the choice to the
  /// automatic picker: an application that is playing, or the default
  /// microphone while everything is silent.
  void setSpeechCaptureDevice(String value) {
    _speechCaptureDevice = value;
    _storageService.setString('speech_capture_device', value);
    notifyListeners();
  }

  /// Verbose logging of the capture + transcription pipeline.
  void setSpeechDebugLogging(bool value) {
    _speechDebugLogging = value;
    _storageService.setBool('speech_debug_logging', value);
    notifyListeners();
  }

  void setScreenshotAutoOcr(bool value) {
    _screenshotAutoOcr = value;
    _storageService.setBool('screenshot_auto_ocr', value);
    notifyListeners();
  }

  void setScreenshotAutoTranslate(bool value) {
    _screenshotAutoTranslate = value;
    _storageService.setBool('screenshot_auto_translate', value);
    notifyListeners();
  }

  void setOcrLanguage(String value) {
    _ocrLanguage = value;
    _storageService.setString('ocr_language', value);
    notifyListeners();
  }

  void setScreenshotCopyOcrText(bool value) {
    _screenshotCopyOcrText = value;
    _storageService.setBool('screenshot_copy_ocr_text', value);
    notifyListeners();
  }

  void setScreenshotCopyImage(bool value) {
    _screenshotCopyImage = value;
    _storageService.setBool('screenshot_copy_image', value);
    notifyListeners();
  }

  void setScreenshotAutoIntervalMin(int value) {
    setScreenshotAutoIntervalSec(value * 60);
  }

  void setScreenshotAutoIntervalSec(int value) {
    _screenshotAutoIntervalSec = value < 0 ? 0 : value;
    _storageService.setInt(
      'screenshot_auto_interval_sec',
      _screenshotAutoIntervalSec,
    );
    notifyListeners();
  }

  void setScreenshotAutoUseRegion(bool value) {
    _screenshotAutoUseRegion = value;
    _storageService.setBool('screenshot_auto_use_region', value);
    notifyListeners();
  }

  /// Sets the directory screenshots are written to. An empty value
  /// restores the default (the app's documents folder).
  void setScreenshotDirectory(String path) {
    _screenshotDirectory = path.trim();
    _storageService.setString('screenshot_directory', _screenshotDirectory);
    notifyListeners();
  }

  void setLiveOcrEnabled(bool value) {
    _liveOcrEnabled = value;
    _storageService.setBool('live_ocr_enabled', value);
    notifyListeners();
  }

  void setLiveOcrIntervalSec(int value) {
    _liveOcrIntervalSec = value.clamp(1, 60);
    _storageService.setInt('live_ocr_interval_sec', _liveOcrIntervalSec);
    notifyListeners();
  }

  void setLiveOcrRequiredRepeats(int value) {
    _liveOcrRequiredRepeats = value.clamp(1, 10);
    _storageService.setInt(
      'live_ocr_required_repeats',
      _liveOcrRequiredRepeats,
    );
    notifyListeners();
  }

  void setLiveOcrShowTranslation(bool value) {
    _liveOcrShowTranslation = value;
    _storageService.setBool('live_ocr_show_translation', value);
    notifyListeners();
  }

  void setLiveOcrUseFullscreen(bool value) {
    _liveOcrUseFullscreen = value;
    _storageService.setBool('live_ocr_use_fullscreen', value);
    notifyListeners();
  }

  void setAutoConvertInput(bool value) {
    _autoConvertInput = value;
    _storageService.setBool('auto_convert_japanese', value);
    notifyListeners();
  }

  void setDefaultScreenIndex(int value) {
    // The valid range is the navigation destination count, which lives
    // in the presentation layer; the shell clamps out-of-range values
    // when it reads this index, so only reject negatives here.
    if (value >= 0) {
      _defaultScreenIndex = value;
      _storageService.setInt('default_screen_index', value);
      notifyListeners();
    }
  }

  void setAutoPasteReader(bool value) {
    _autoPasteReader = value;
    _storageService.setBool('auto_paste_reader', value);
    notifyListeners();
  }

  void setShowWiktionary(bool value) {
    _showWiktionary = value;
    _storageService.setBool('show_wiktionary', value);
    notifyListeners();
  }

  void setShowInlineDefinitions(bool value) {
    _showInlineDefinitions = value;
    _storageService.setBool('show_inline_definitions', value);
    notifyListeners();
  }

  void setShowHoverDefinitions(bool value) {
    _showHoverDefinitions = value;
    _storageService.setBool('show_hover_definitions', value);
    notifyListeners();
  }

  void setUseLocalTranslation(bool value) {
    _useLocalTranslation = value;
    _storageService.setBool('use_local_translation', value);
    notifyListeners();
  }

  void setTranslationProvider(TranslationProvider value) {
    _translationProvider = value;
    _storageService.setString('translation_provider', value.name);
    notifyListeners();
  }

  void setHoverPopupSize(double value) {
    _hoverPopupSize = value;
    _storageService.setDouble('hover_popup_size', value);
    notifyListeners();
  }

  String get layoutMode => _layoutMode;
  double get paddingScale => _paddingScale;
  double get marginScale => _marginScale;
  double get borderRadiusScale => _borderRadiusScale;
  double get borderWidthScale => _borderWidthScale;
  double get videoPlaybackSpeed => _videoPlaybackSpeed;
  double get videoSubtitleScale => _videoSubtitleScale;
  int get videoSubtitleOffsetMs => _videoSubtitleOffsetMs;

  /// Auto reading display above words: `off`, `furigana`, `pinyin` or
  /// `auto` (picks from the text's language).
  String get readingStyle => _readingStyle;
  bool get wordColoringEnabled => _wordColoringEnabled;

  /// Textbox height cap as a fraction of viewport height.
  double get inputMaxHeightFraction => _inputMaxHeightFraction;

  /// Analyse-tab words per page; 0 means unlimited.
  int get analysisPageLines => _analysisPageLines;
  int get analysisPageChars => _analysisPageChars;

  /// Document-store backend: 'sqlite' | 'files'.
  String get storageBackend => _storageBackend;

  /// Wiktionary lookup language: 'auto' or an explicit subdomain code.
  String get wiktionaryLanguage => _wiktionaryLanguage;

  /// Whether the analyze screen groups cards under sentences.
  bool get sentenceSplitEnabled => _sentenceSplitEnabled;

  /// Characters that end a sentence in the analyze screen.
  List<String> get sentenceTerminators =>
      List.unmodifiable(_sentenceTerminators);

  /// The analyzer's segmentation options for the current settings.
  SentenceSplitOptions get sentenceSplitOptions => SentenceSplitOptions(
    terminators: _sentenceTerminators,
    split: _sentenceSplitEnabled,
  );

  /// Toggle analyze-screen sentence grouping.
  void setSentenceSplitEnabled(bool value) {
    _sentenceSplitEnabled = value;
    _storageService.setBool('sentence_split_enabled', value);
    notifyListeners();
  }

  /// Replace the sentence terminator set (comma-joined storage).
  void setSentenceTerminators(List<String> value) {
    final cleaned = value
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList(growable: false);
    _sentenceTerminators = cleaned.isEmpty
        ? List.of(SentenceSplitOptions.defaultTerminators)
        : cleaned;
    _storageService.setString(
      'sentence_terminators',
      _sentenceTerminators.join(','),
    );
    notifyListeners();
  }

  /// Word-card display mode (compact/normal/full/single-element modes).
  String get cardDisplayMode => _cardDisplayMode;
  bool get filterHideParticles => _filterHideParticles;
  bool get filterHideKnownWords => _filterHideKnownWords;
  bool get filterHideKana => _filterHideKana;

  /// Playback speed for the video player, clamped to a usable range.
  void setVideoPlaybackSpeed(double value) {
    _videoPlaybackSpeed = value.clamp(0.25, 2.0);
    _storageService.setDouble('video_playback_speed', _videoPlaybackSpeed);
    notifyListeners();
  }

  /// Subtitle text scale for the video player, on top of the UI font scale.
  void setVideoSubtitleScale(double value) {
    _videoSubtitleScale = value.clamp(0.5, 2.5);
    _storageService.setDouble('video_subtitle_scale', _videoSubtitleScale);
    notifyListeners();
  }

  /// Subtitle delay in milliseconds; positive shifts subs later relative to
  /// the video, negative earlier.
  void setVideoSubtitleOffset(int value) {
    _videoSubtitleOffsetMs = value.clamp(-30000, 30000);
    _storageService.setInt('video_subtitle_offset_ms', _videoSubtitleOffsetMs);
    notifyListeners();
  }

  /// Which reading to show above words: `off`, `furigana`, `pinyin` or
  /// `auto`. Anything else collapses to `off`.
  void setReadingStyle(String value) {
    const valid = {'off', 'furigana', 'pinyin', 'auto'};
    _readingStyle = valid.contains(value) ? value : 'off';
    _storageService.setString('reading_style', _readingStyle);
    notifyListeners();
  }

  /// Coloring by word state (learned/favorite/saved) and word type.
  void setWordColoringEnabled(bool value) {
    _wordColoringEnabled = value;
    _storageService.setBool('word_coloring_enabled', value);
    notifyListeners();
  }

  /// Document-store backend; takes effect on next app start (each
  /// store imports its legacy data on first access, so switching is
  /// seamless).
  void setStorageBackend(String value) {
    _storageBackend = value == 'files' ? 'files' : 'sqlite';
    _storageService.setString('storage_backend', _storageBackend);
    notifyListeners();
  }

  /// Wiktionary lookup language ('auto' or a subdomain code).
  void setWiktionaryLanguage(String value) {
    _wiktionaryLanguage = value.isEmpty ? 'auto' : value;
    _storageService.setString('wiktionary_language', _wiktionaryLanguage);
    notifyListeners();
  }

  /// Textbox height cap as a fraction of viewport height (0.1–1.0).
  void setInputMaxHeightFraction(double value) {
    _inputMaxHeightFraction = value.clamp(0.1, 1.0);
    _storageService.setDouble(
      'input_max_height_fraction',
      _inputMaxHeightFraction,
    );
    notifyListeners();
  }

  /// Analyse-tab words per page; 0 = unlimited.
  void setAnalysisPageLines(int value) {
    _analysisPageLines = value.clamp(0, 10000);
    _storageService.setInt('analysis_page_lines', _analysisPageLines);
    // provider reads this on next build; notification via analyzerProvider
    notifyListeners();
  }

  /// Analyse-tab characters per page (prompt+answer+reading budget);
  /// 0 = unlimited.
  void setAnalysisPageChars(int value) {
    _analysisPageChars = value.clamp(0, 1000000);
    _storageService.setInt('analysis_page_chars', _analysisPageChars);
    notifyListeners();
  }

  /// Word-card display mode.
  void setCardDisplayMode(String value) {
    const valid = {
      'compact',
      'normal',
      'full',
      'onlyWord',
      'onlyReading',
      'onlyWordReading',
      'onlyWordDefinition',
    };
    _cardDisplayMode = valid.contains(value) ? value : 'compact';
    _storageService.setString('card_display_mode', _cardDisplayMode);
    notifyListeners();
  }

  void setFilterHideParticles(bool value) {
    _filterHideParticles = value;
    _storageService.setBool('filter_hide_particles', value);
    notifyListeners();
  }

  void setFilterHideKnownWords(bool value) {
    _filterHideKnownWords = value;
    _storageService.setBool('filter_hide_known_words', value);
    notifyListeners();
  }

  void setFilterHideKana(bool value) {
    _filterHideKana = value;
    _storageService.setBool('filter_hide_kana', value);
    notifyListeners();
  }

  // Video tab recents

  List<Map<String, dynamic>> get recentVideos => _recentVideos;
  List<Map<String, dynamic>> get recentSubtitles => _recentSubtitles;

  /// Record or update a recently opened video, keyed by [entry]'s
  /// `source` (file path or canonical YouTube URL). Newest first, capped.
  void recordRecentVideo(Map<String, dynamic> entry) {
    final source = entry['source'];
    _recentVideos.removeWhere((e) => e['source'] == source);
    _recentVideos.insert(0, entry);
    if (_recentVideos.length > 20) {
      _recentVideos.removeRange(20, _recentVideos.length);
    }
    _storageService.setString('recent_videos', jsonEncode(_recentVideos));
    notifyListeners();
  }

  /// Update watch progress for a source. Silent — progress ticks must
  /// not rebuild the whole app.
  void updateRecentVideoProgress(
    String source,
    int lastPositionMs,
    int watchedMs,
  ) {
    for (final entry in _recentVideos) {
      if (entry['source'] == source) {
        entry['lastPositionMs'] = lastPositionMs;
        entry['watchedMs'] = watchedMs;
        entry['lastWatchedAt'] = DateTime.now().millisecondsSinceEpoch;
        _storageService.setString('recent_videos', jsonEncode(_recentVideos));
        return;
      }
    }
  }

  /// Record or update a recently used subtitle source, keyed by its
  /// `key` (file path or a name for pasted content). Newest first.
  void recordRecentSubtitle(Map<String, dynamic> entry) {
    final key = entry['key'];
    _recentSubtitles.removeWhere((e) => e['key'] == key);
    _recentSubtitles.insert(0, entry);
    if (_recentSubtitles.length > 10) {
      _recentSubtitles.removeRange(10, _recentSubtitles.length);
    }
    _storageService.setString('recent_subtitles', jsonEncode(_recentSubtitles));
    notifyListeners();
  }

  /// Forget a subtitle recent (a file that no longer exists, say).
  void removeRecentSubtitle(String key) {
    _recentSubtitles.removeWhere((e) => e['key'] == key);
    _storageService.setString('recent_subtitles', jsonEncode(_recentSubtitles));
    notifyListeners();
  }

  void setLayoutMode(String value) {
    _layoutMode = value;
    _storageService.setString('layout_mode', value);
    notifyListeners();
  }

  /// Layout modes selectable in settings, mirroring [LayoutMode].
  static const Set<String> validLayoutModes = {
    'auto',
    'mobile',
    'tablet',
    'desktop',
  };

  /// Normalizes a persisted layout mode. `centered` was removed when the
  /// content width cap was dropped, so stored values pointing at it (or any
  /// value written by an older/corrupt build) fall back to `auto` — the
  /// settings SegmentedButton asserts its selection is one of its segments.
  static String _migrateLayoutMode(String? stored) =>
      (stored != null && validLayoutModes.contains(stored)) ? stored : 'auto';

  void setPaddingScale(double value) {
    _paddingScale = value;
    _storageService.setDouble('padding_scale', value);
    notifyListeners();
  }

  void setMarginScale(double value) {
    _marginScale = value;
    _storageService.setDouble('margin_scale', value);
    notifyListeners();
  }

  void setBorderRadiusScale(double value) {
    _borderRadiusScale = value;
    _storageService.setDouble('border_radius_scale', value);
    notifyListeners();
  }

  void setBorderWidthScale(double value) {
    _borderWidthScale = value;
    _storageService.setDouble('border_width_scale', value);
    notifyListeners();
  }

  void setHoverPopupDelay(int value) {
    _hoverPopupDelay = value;
    _storageService.setInt('hover_popup_delay', value);
    notifyListeners();
  }

  void setHoverPopupModifier(String value) {
    _hoverPopupModifier = value;
    _storageService.setString('hover_popup_modifier', value);
    notifyListeners();
  }

  void setHoverPopupLanguages(List<String> value) {
    _hoverPopupLanguages = value;
    _storageService.setStringList('hover_popup_languages', value);
    notifyListeners();
  }

  void setProfileActivationScreen(String value) {
    _profileActivationScreen = value;
    _storageService.setString('profile_activation_screen', value);
    notifyListeners();
  }

  void setProfileActivationApp(String value) {
    _profileActivationApp = value;
    _storageService.setString('profile_activation_app', value);
    notifyListeners();
  }

  // Word management
  void addSavedWord(String word, {Map<String, dynamic>? details}) {
    if (!_savedWords.contains(word)) {
      _savedWords.add(word);
      if (details != null) {
        _savedWordsDetails[word] = details;
      }
      _persistSavedWords();
      notifyListeners();
    }
  }

  void removeSavedWord(String word) {
    _savedWords.remove(word);
    _savedWordsDetails.remove(word);
    _persistSavedWords();
    notifyListeners();
  }

  void addFavoriteWord(String word) {
    if (!_favoriteWords.contains(word)) {
      _favoriteWords.add(word);
      _persistFavoriteWords();
      notifyListeners();
    }
  }

  void removeFavoriteWord(String word) {
    _favoriteWords.remove(word);
    _persistFavoriteWords();
    notifyListeners();
  }

  void addAnkiWord(String word) {
    if (!_ankiWords.contains(word)) {
      _ankiWords.add(word);
      _persistAnkiWords();
      notifyListeners();
    }
  }

  void removeAnkiWord(String word) {
    _ankiWords.remove(word);
    _persistAnkiWords();
    notifyListeners();
  }

  void addToSearchHistory(String query) {
    if (query.isNotEmpty && !_searchHistory.contains(query)) {
      _searchHistory.insert(0, query);
      if (_searchHistory.length > 50) {
        _searchHistory.removeLast();
      }
      _storageService.setStringList('search_history', _searchHistory);
      notifyListeners();
    }
  }

  // Private methods
  void _loadSettings() {
    try {
      _clipboardMonitor = _storageService.getBool('clipboard_monitor') ?? false;
      // First run has no stored language. 'ja' was hardcoded as the default,
      // hiding every other UI language (English included) for anyone not on
      // a ja locale (issue: first startup always shows Japanese). Follow the
      // device locale instead when a translation exists, else fall back to
      // English — ja/zh/es only when the device asks for them.
      _language =
          _storageService.getStringSync('language') ??
          normalizeLanguageCode(_systemLocaleCode()) ??
          'en';
      _learningLanguage =
          _storageService.getStringSync('learning_language') ?? _language;
      // Ensure language code is valid - fix any legacy data that might have display names instead of codes
      if (!LanguageOption.all.any((option) => option.code == _language)) {
        // If the saved language is not a valid code, it might be a display name
        // Look it up in a simple mapping to convert it back to a code
        final languageMap = {
          'Japanese': 'ja',
          'Chinese': 'zh',
          'Korean': 'ko',
          'English': 'en',
          'French': 'fr',
          'Spanish': 'es',
          'German': 'de',
          'Italian': 'it',
          'Portuguese': 'pt',
          'Russian': 'ru',
          'Arabic': 'ar',
          'Hindi': 'hi',
          'Afrikaans': 'af',
          'Bulgarian': 'bg',
          'Catalan': 'ca',
          'Croatian': 'hr',
          'Czech': 'cs',
          'Danish': 'da',
          'Dutch': 'nl',
          'Estonian': 'et',
          'Filipino': 'tl',
          'Finnish': 'fi',
          'Greek': 'el',
          'Hebrew': 'iw',
          'Hungarian': 'hu',
          'Indonesian': 'id',
          'Latvian': 'lv',
          'Lithuanian': 'lt',
          'Norwegian': 'no',
          'Polish': 'pl',
          'Romanian': 'ro',
          'Serbian': 'sr',
          'Slovak': 'sk',
          'Slovenian': 'sl',
          'Swedish': 'sv',
          'Thai': 'th',
          'Turkish': 'tr',
          'Ukrainian': 'uk',
          'Vietnamese': 'vi',
        };

        final correctedCode = languageMap[_language] ?? 'ja';
        _language = correctedCode;
        // Update the saved value to be correct
        _storageService.setString('language', _language);
        // Notify listeners so the UI updates with the corrected language
        notifyListeners();
      }
      _darkMode = _storageService.getBool('dark_mode') ?? false;
      // Load theme mode with fallback to system
      final themeModeString = _storageService.getStringSync('theme_mode');
      _themeMode = _parseThemeMode(themeModeString) ?? ThemeMode.system;
      _showParticles = _storageService.getBool('show_particles') ?? true;
      _showKanji = _storageService.getBool('show_kanji') ?? true;
      _minFrequency = _storageService.getInt('min_frequency') ?? -1;
      _autoHideNavigation =
          _storageService.getBool('auto_hide_navigation') ?? true;
      _defaultFlexMode = _storageService.getBool('default_flex_mode') ?? false;
      // Persisted doubles can be corrupt/NaN after a bad backup restore
      // or cloud sync. Sliders assert on out-of-range values, which
      // turns the whole Settings screen into a red/white error screen.
      _zoomLevel = _sanitizeDouble(
        _storageService.getDouble('zoom_level'),
        1.0,
        0.5,
        3.0,
      );
      _fontSizeMultiplier = _sanitizeDouble(
        _storageService.getDouble('font_size_multiplier'),
        1.0,
        FontZoom.minMultiplier,
        FontZoom.maxMultiplier,
      );
      _fontZoomStep = _sanitizeDouble(
        _storageService.getDouble('font_zoom_step'),
        FontZoom.defaultStep,
        FontZoom.minStep,
        FontZoom.maxStep,
      );
      _fontSettings = FontSettings.deserialize(
        _storageService.getStringSync('font_settings'),
      );
      _currentProfile =
          _storageService.getStringSync('current_profile') ?? 'Default';
      _searchHistory = _storageService.getStringList('search_history') ?? [];
      _etymologyLanguages =
          _storageService.getStringList('etymology_languages') ??
          ['en', 'zh', 'ja'];
      _autoTranslate = _storageService.getBool('auto_translate') ?? false;
      _ankiDecks = _storageService.getStringList('anki_decks') ?? ['Default'];
      _currentAnkiDeck =
          _storageService.getStringSync('current_anki_deck') ?? 'Default';
      _ankiConnectUrl =
          _storageService.getStringSync('anki_connect_url') ??
          'http://127.0.0.1:8765';
      _whisperSubsUrl = _storageService.getStringSync('whisper_subs_url') ?? '';
      _whisperSubsApiKey =
          _storageService.getStringSync('whisper_subs_api_key') ?? '';
      _ankiConnectEnabled =
          _storageService.getBool('anki_connect_enabled') ?? false;
      _ankiConnectModel =
          _storageService.getStringSync('anki_connect_model') ?? 'Basic';
      _ankiSyncOnSave = _storageService.getBool('anki_sync_on_save') ?? false;
      _profiles = _storageService.getStringList('profiles') ?? ['Default'];
      _clipboardAutoDetect =
          _storageService.getBool('clipboard_auto_detect') ?? false;
      _clipboardAutoSearchMode = ClipboardAutoSearchMode.values.firstWhere(
        (m) =>
            m.name ==
            (_storageService.getStringSync('clipboard_auto_search_mode') ??
                ClipboardAutoSearchMode.historyOnly.name),
        orElse: () => ClipboardAutoSearchMode.historyOnly,
      );
      _clipboardAutoSearchFocusedOnly =
          _storageService.getBool('clipboard_auto_search_focused_only') ??
          false;
      _clipboardAutoSearchRegex =
          _storageService.getStringSync('clipboard_auto_search_regex') ?? '';
      _forvoAudioEnabled =
          _storageService.getBool('forvo_audio_enabled') ?? false;
      _forvoApiKey = _storageService.getStringSync('forvo_api_key') ?? '';
      _ocrApiKey = _storageService.getStringSync('ocr_api_key') ?? '';
      _ocrApiEndpoint = _storageService.getStringSync('ocr_api_endpoint') ?? '';
      _ocrEngine = _storageService.getStringSync('ocr_engine') ?? '';
      _speechEngine =
          _storageService.getStringSync('speech_engine') ?? 'whisper';
      _speechModelSize =
          _storageService.getStringSync('speech_model_size') ?? 'base';
      _speechSensitivity = _storageService.getInt('speech_sensitivity') ?? 3;
      _speechAutoTranslate =
          _storageService.getBool('speech_auto_translate') ?? false;
      _speechSideBySide =
          _storageService.getBool('speech_side_by_side') ?? false;
      _speechLanguage =
          _storageService.getStringSync('speech_language') ?? 'auto';
      _sttType = _storageService.getStringSync('stt_type') == 'api'
          ? 'api'
          : 'local';
      _sttApiUrl = _storageService.getStringSync('stt_api_url') ?? '';
      _sttApiKey = _storageService.getStringSync('stt_api_key') ?? '';
      _pinnedSpeechLanguages =
          _storageService.getStringList('pinned_speech_languages') ?? [];
      _speechTtsReadback =
          _storageService.getBool('speech_tts_readback') ?? false;
      _speechFadeOut = _storageService.getBool('speech_fade_out') ?? false;
      _speechAutoCards = _storageService.getBool('speech_auto_cards') ?? true;
      _speechTextScale = _storageService.getDouble('speech_text_scale') ?? 1.5;
      _speechImmersive = _storageService.getBool('speech_immersive') ?? false;
      _speechShowTimestamps =
          _storageService.getBool('speech_show_timestamps') ?? true;
      _speechCaptureDevice =
          _storageService.getStringSync('speech_capture_device') ?? 'auto';
      _speechDebugLogging =
          _storageService.getBool('speech_debug_logging') ?? false;
      _screenshotAutoOcr =
          _storageService.getBool('screenshot_auto_ocr') ?? false;
      _screenshotAutoTranslate =
          _storageService.getBool('screenshot_auto_translate') ?? false;
      _ocrLanguage = _storageService.getStringSync('ocr_language') ?? '';
      _screenshotCopyOcrText =
          _storageService.getBool('screenshot_copy_ocr_text') ?? false;
      _screenshotCopyImage =
          _storageService.getBool('screenshot_copy_image') ?? false;
      final storedSeconds = _storageService.getInt(
        'screenshot_auto_interval_sec',
      );
      _screenshotAutoIntervalSec =
          storedSeconds ??
          (_storageService.getInt('screenshot_auto_interval_min') ?? 0) * 60;
      _screenshotAutoUseRegion =
          _storageService.getBool('screenshot_auto_use_region') ?? false;
      _screenshotDirectory =
          _storageService.getStringSync('screenshot_directory') ?? '';
      _liveOcrEnabled = _storageService.getBool('live_ocr_enabled') ?? false;
      _liveOcrIntervalSec =
          _storageService.getInt('live_ocr_interval_sec') ?? 2;
      _liveOcrRequiredRepeats =
          _storageService.getInt('live_ocr_required_repeats') ?? 2;
      _liveOcrShowTranslation =
          _storageService.getBool('live_ocr_show_translation') ?? true;
      _liveOcrUseFullscreen =
          _storageService.getBool('live_ocr_use_fullscreen') ?? false;
      _autoConvertInput =
          _storageService.getBool('auto_convert_japanese') ?? true;
      _defaultScreenIndex = _storageService.getInt('default_screen_index') ?? 0;
      _autoPasteReader = _storageService.getBool('auto_paste_reader') ?? false;
      _showWiktionary = _storageService.getBool('show_wiktionary') ?? true;
      _showInlineDefinitions =
          _storageService.getBool('show_inline_definitions') ?? true;
      _showHoverDefinitions =
          _storageService.getBool('show_hover_definitions') ?? true;
      _useLocalTranslation =
          _storageService.getBool('use_local_translation') ?? false;
      _layoutMode = _migrateLayoutMode(
        _storageService.getStringSync('layout_mode'),
      );
      _paddingScale = _storageService.getDouble('padding_scale') ?? 1.0;
      _marginScale = _storageService.getDouble('margin_scale') ?? 1.0;
      _borderRadiusScale =
          _storageService.getDouble('border_radius_scale') ?? 1.0;
      _borderWidthScale =
          _storageService.getDouble('border_width_scale') ?? 1.0;
      _videoPlaybackSpeed =
          _storageService.getDouble('video_playback_speed') ?? 1.0;
      _videoSubtitleScale =
          _storageService.getDouble('video_subtitle_scale') ?? 1.0;
      _videoSubtitleOffsetMs =
          _storageService.getInt('video_subtitle_offset_ms') ?? 0;
      _recentVideos = _decodeStoredList(
        _storageService.getStringSync('recent_videos'),
      );
      _recentSubtitles = _decodeStoredList(
        _storageService.getStringSync('recent_subtitles'),
      );
      // No stored value means "never chose": ruby starts on (auto).
      final savedReadingStyle = _storageService.getStringSync('reading_style');
      _readingStyle =
          const {
            'furigana',
            'pinyin',
            'auto',
            'off',
          }.contains(savedReadingStyle)
          ? savedReadingStyle!
          : 'auto';
      _speechTextFilter =
          _storageService.getStringSync('speech_text_filter') ?? '';
      _wordColoringEnabled =
          _storageService.getBool('word_coloring_enabled') ?? false;
      _inputMaxHeightFraction =
          (_storageService.getDouble('input_max_height_fraction') ?? 0.5).clamp(
            0.1,
            1.0,
          );
      _wiktionaryLanguage =
          _storageService.getStringSync('wiktionary_language') ?? 'auto';
      _storageBackend =
          _storageService.getStringSync('storage_backend') == 'files'
          ? 'files'
          : 'sqlite';
      _sentenceSplitEnabled =
          _storageService.getBool('sentence_split_enabled') ?? true;
      final savedTerminators = _storageService.getStringSync(
        'sentence_terminators',
      );
      if (savedTerminators != null && savedTerminators.trim().isNotEmpty) {
        _sentenceTerminators = savedTerminators
            .split(',')
            .map((c) => c.trim())
            .where((c) => c.isNotEmpty)
            .toList(growable: false);
      }
      _analysisPageLines =
          (_storageService.getInt('analysis_page_lines') ?? 100).clamp(
            0,
            10000,
          );
      _analysisPageChars = (_storageService.getInt('analysis_page_chars') ?? 0)
          .clamp(0, 1000000);
      final savedCardMode = _storageService.getStringSync('card_display_mode');
      _cardDisplayMode =
          const {
            'compact',
            'normal',
            'full',
            'onlyWord',
            'onlyReading',
            'onlyWordReading',
            'onlyWordDefinition',
          }.contains(savedCardMode)
          ? savedCardMode!
          : 'compact';
      _filterHideParticles =
          _storageService.getBool('filter_hide_particles') ?? false;
      _filterHideKnownWords =
          _storageService.getBool('filter_hide_known_words') ?? false;
      _filterHideKana = _storageService.getBool('filter_hide_kana') ?? false;
      final savedProvider = _storageService.getStringSync(
        'translation_provider',
      );
      _translationProvider = TranslationProvider.values.firstWhere(
        (e) => e.name == savedProvider,
        orElse: () => TranslationProvider.googleCloud,
      );
      // Load popup settings
      _hoverPopupSize = _storageService.getDouble('hover_popup_size') ?? 1.0;
      _hoverPopupDelay = _storageService.getInt('hover_popup_delay') ?? 300;
      _hoverPopupModifier =
          _storageService.getStringSync('hover_popup_modifier') ?? 'none';
      _hoverPopupLanguages =
          _storageService.getStringList('hover_popup_languages') ?? [];
      // Load profile activation
      _profileActivationScreen =
          _storageService.getStringSync('profile_activation_screen') ?? 'all';
      _profileActivationApp =
          _storageService.getStringSync('profile_activation_app') ?? 'default';
      // A stale index from an older build (fewer destinations) is
      // clamped by the shell when it opens the app.
      if (_defaultScreenIndex < 0) {
        _defaultScreenIndex = 0;
      }
    } catch (e) {
      // Handle the case where preferences are not initialized yet
      // Set default values
      _clipboardMonitor = false;
      _language = 'ja';
      _darkMode = false;
      _showParticles = true;
      _showKanji = true;
      _minFrequency = -1;
      _autoHideNavigation = true;
      _defaultFlexMode = false;
      _currentProfile = 'Default';
      _searchHistory = [];
      _etymologyLanguages = ['en', 'zh', 'ja'];
      _autoTranslate = false;
      _ankiDecks = ['Default'];
      _currentAnkiDeck = 'Default';
      _ankiConnectUrl = 'http://127.0.0.1:8765';
      _ankiConnectEnabled = false;
      _whisperSubsUrl = '';
      _whisperSubsApiKey = '';
      _ankiConnectModel = 'Basic';
      _ankiSyncOnSave = false;
      _profiles = ['Default'];
      _clipboardAutoDetect = false;
      _forvoAudioEnabled = false;
      _forvoApiKey = '';
      _showWiktionary = true;
      _showInlineDefinitions = true;
      _showHoverDefinitions = true;
      _useLocalTranslation = false;
      _translationProvider = TranslationProvider.googleCloud;
      _defaultScreenIndex = 0;
      // Popup defaults
      _hoverPopupSize = 1.0;
      _hoverPopupDelay = 300;
      _hoverPopupModifier = 'none';
      _hoverPopupLanguages = [];
      // Profile activation defaults
      _profileActivationScreen = 'all';
      _profileActivationApp = 'default';
      // Layout defaults
      _layoutMode = 'auto';
      _paddingScale = 1.0;
      _marginScale = 1.0;
      _borderRadiusScale = 1.0;
      _borderWidthScale = 1.0;
      // Video player defaults
      _videoPlaybackSpeed = 1.0;
      _videoSubtitleScale = 1.0;
      _videoSubtitleOffsetMs = 0;
      _recentVideos = [];
      _recentSubtitles = [];
      // Reading display defaults: ruby (furigana/pinyin) on, auto-selected
      _readingStyle = 'auto';
      _wordColoringEnabled = false;
      // Analyse-tab defaults
      _inputMaxHeightFraction = 0.5;
      _analysisPageLines = 100;
      _wiktionaryLanguage = 'auto';
      _sentenceSplitEnabled = true;
      _sentenceTerminators = List.of(SentenceSplitOptions.defaultTerminators);
      _cardDisplayMode = 'compact';
      _filterHideParticles = false;
      _filterHideKnownWords = false;
      _filterHideKana = false;
    }
  }

  /// Decode a JSON list previously stored with [jsonEncode]; corrupt or
  /// non-list payloads fall back to empty rather than killing the load.
  static List<Map<String, dynamic>> _decodeStoredList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList();
      }
    } on Object {
      // corrupt payload
    }
    return [];
  }

  void _loadSavedWords() async {
    try {
      _savedWords = _storageService.getStringList('saved_words') ?? [];
      final savedDetailsJson = _storageService.getStringSync(
        'saved_words_details',
      );
      if (savedDetailsJson != null) {
        try {
          _savedWordsDetails = Map<String, dynamic>.from(
            await _storageService.getJson('saved_words_details') ?? {},
          );
        } catch (e) {
          _savedWordsDetails = {};
        }
      }
    } catch (e) {
      _savedWords = [];
      _savedWordsDetails = {};
    }
  }

  void _loadFavoriteWords() {
    try {
      _favoriteWords = _storageService.getStringList('favorite_words') ?? [];
    } catch (e) {
      _favoriteWords = [];
    }
  }

  void _loadAnkiWords() {
    try {
      _ankiWords = _storageService.getStringList('anki_words') ?? [];
    } catch (e) {
      _ankiWords = [];
    }
  }

  void _loadDeletedWords() {
    try {
      _deletedWords = _storageService.getStringList('deleted_words') ?? [];
    } catch (e) {
      _deletedWords = [];
    }
  }

  void _persistSavedWords() {
    _storageService.setStringList('saved_words', _savedWords);
    _storageService.setJson('saved_words_details', _savedWordsDetails);
  }

  void _persistFavoriteWords() {
    _storageService.setStringList('favorite_words', _favoriteWords);
  }

  void _persistAnkiWords() {
    _storageService.setStringList('anki_words', _ankiWords);
  }

  // Word list functionality (deleted words)
  List<String> _deletedWords = [];

  List<String> get deletedWords => _deletedWords;

  bool isWordDeleted(String word) => _deletedWords.contains(word);

  Future<void> deleteWord(String word) async {
    if (!_deletedWords.contains(word)) {
      _deletedWords.add(word);
      await _storageService.addToDeletedWords(word);
      notifyListeners();
    }
  }

  Future<void> undeleteWord(String word) async {
    if (_deletedWords.contains(word)) {
      _deletedWords.remove(word);
      await _storageService.removeFromDeletedWords(word);
      notifyListeners();
    }
  }

  // Favorite words methods
  bool isWordFavorite(String word) => _favoriteWords.contains(word);

  Future<void> toggleFavoriteWord(
    String word, {
    required bool isFavorite,
  }) async {
    if (isFavorite) {
      if (!_favoriteWords.contains(word)) {
        _favoriteWords.add(word);
      }
    } else {
      _favoriteWords.remove(word);
    }
    await _storageService.setStringList('favorite_words', _favoriteWords);
    notifyListeners();
  }
}
