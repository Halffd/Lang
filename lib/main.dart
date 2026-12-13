import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:lang/utils/layout_config.dart';
import 'package:lang/core/ipc/ipc.dart';
import 'package:lang/core/services/socket_ipc_service.dart';
import 'package:lang/data/dictionaries/chinese_dictionary.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'l10n/app_localizations.dart';
import 'presentation/widgets/structured_definition.dart';
import 'utils/font_scale.dart';
import 'utils/japanese_grammar.dart';
import 'utils/popup_scan_blocker.dart';
import 'utils/script_converter.dart';
import 'utils/compound_reading.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'core/services/app_storage.dart';
import 'core/services/clipboard_manager_service.dart';
import 'core/services/mobile_listening_service.dart';
import 'presentation/screens/clipboard_manager_screen.dart';
import 'core/services/clipboard_monitor_service.dart';
import 'core/services/history_service.dart';
import 'core/services/image_clipboard_service.dart';
import 'core/services/live_ocr/live_ocr_controller.dart';
import 'core/services/live_ocr/live_ocr_service.dart';
import 'core/services/ocr_debug_log.dart';
import 'core/services/ocr_history_service.dart';
import 'core/services/popup_dictionary_controller.dart';
import 'core/services/screenshot_service.dart';
import 'core/services/supabase_service.dart';
import 'data/services/ocr_service.dart';
import 'core/services/anki_add_service.dart';
import 'core/services/realtime_sync_service.dart';
import 'core/services/storage_service.dart';
import 'core/services/desktop_ipc_service.dart';
import 'data/datasources/ai_local_data_source.dart';
import 'data/datasources/ai_remote_data_source.dart';
import 'data/repositories/ai_repository_impl.dart';
import 'data/repositories/srs_service.dart';
import 'domain/entities/dictionary.dart'
    show DictionaryEntry, YomichanSearchResult;
import 'domain/entities/app_state.dart';
import 'domain/entities/popup_dictionary_config.dart';
import 'domain/entities/translation_model.dart';
import 'presentation/providers/analyzer_provider.dart';
import 'presentation/widgets/bottom_bar.dart';
import 'presentation/widgets/global_search_overlay.dart';
import 'presentation/widgets/app_context_menu_scope.dart';
import 'presentation/nav_destinations.dart';
import 'presentation/providers/ai_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide User;
import 'data/datasources/supabase_data_source.dart';
import 'core/services/srs_service.dart' as srs_core;
import 'presentation/providers/srs_provider.dart';
import 'presentation/providers/supabase_provider.dart';
import 'presentation/providers/user_profile_provider.dart';
import 'presentation/providers/user_data_provider.dart';
import 'presentation/screens/reader/pip_windows.dart';
import 'presentation/screens/settings_screen.dart';
import 'presentation/screens/srs_screen.dart';
import 'presentation/widgets/user_badge.dart';
import 'presentation/widgets/font_zoom_scope.dart';
import 'presentation/widgets/live_ocr_overlay.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Release-mode build failures used to leave a plain white/blank screen.
  // Keep a readable diagnostic instead of silently losing the whole UI.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  ErrorWidget.builder = (details) => Material(
    color: Colors.red.shade50,
    child: Scaffold(
      backgroundColor: Colors.red.shade50,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Something went wrong:\n${details.exceptionAsString()}',
          style: TextStyle(color: Colors.red.shade900, fontSize: 14),
        ),
      ),
    ),
  );

  // Secondary windows (desktop PiP mini-player, popup captions) run a
  // dedicated app instead of the main shell. Their role arrives in the
  // window arguments (JSON with a "mode" key).
  try {
    final controller = await WindowController.fromCurrentEngine();
    final args0 = controller.arguments;
    if (args0.isNotEmpty && args0.trim().startsWith('{')) {
      final cfg = (jsonDecode(args0) as Map).map(
        (k, v) => MapEntry(k.toString(), v),
      );
      final mode = cfg['mode']?.toString() ?? '';
      if (mode == 'pip') {
        final session = PipSession.fromJson(cfg);
        runApp(PipPlayerApp(session: session));
        return;
      }
      if (mode == 'captions') {
        runApp(const CaptionsWindowApp());
        return;
      }
    }
  } catch (_) {
    // main window (no window definition registered) — fall through
  }

  // Cap the global image cache: the default (100 MiB / 1000 entries)
  // lets full-resolution screenshots and manga pages pile up. 64 MiB of
  // decoded pixels is plenty for thumbnails + a few live views, and the
  // readers decode-on-demand with their own bounded caches.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 64 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 200;

  // video_player ships no desktop implementation; fvp registers the mdk
  // engine as its backend so the player tab plays on Linux and Windows.
  if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) {
    fvp.registerWith();
  }
  // mobile listening mode: background-audio stack for the video tab
  // (media notification, screen-off playback)
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    // A missing plugin / notification permission error here used to
    // abort main() before runApp(), leaving a blank screen on Android.
    try {
      await MobileListeningService.instance.init();
    } catch (e) {
      debugPrint('Mobile listening init failed (non-fatal): $e');
    }
  }
  // Linux in-app webview: register the platform implementation only when
  // WPE WebKit is actually present — the vendored plugin builds a stub on
  // hosts without it (CI), where the browser tab falls back to the
  // system browser instead of a dead embedded webview.
  if (!kIsWeb && Platform.isLinux) {
    var wpeAvailable = false;
    for (final pkg in ['wpe-webkit-2.0', 'wpe-webkit-1.1', 'wpe-webkit-1.0']) {
      try {
        final r = Process.runSync('pkg-config', ['--exists', pkg]);
        if (r.exitCode == 0) {
          wpeAvailable = true;
          break;
        }
      } on ProcessException {
        // Flatpak runtimes do not ship pkg-config. Treat the probe as a
        // negative result and fall back to the system browser.
        break;
      }
    }
    if (wpeAvailable) {
      LinuxInAppWebViewPlatform.registerWith();
    } else {
      debugPrint('WPE WebKit not found — browser tab uses the system browser');
    }
  }

  if (!kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  final desktopIPC = DesktopIPCService();
  if (!kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    await desktopIPC.initialize();
  }

  const supabaseUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: '');
  const supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  final supabaseService = SupabaseService();
  final syncService = RealtimeSyncService();
  final storageService = StorageService();
  await storageService.init();
  SRSService? srsServiceLegacy;
  SupabaseDataSource? supabaseDataSource;
  srs_core.SrsService? srsServiceCore;

  if (supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty) {
    try {
      await supabaseService.init(url: supabaseUrl, anonKey: supabaseAnonKey);
      await supabaseService.signInAnonymously();
      supabaseDataSource = SupabaseDataSource(Supabase.instance.client);
      srsServiceCore = srs_core.SrsService();
      syncService.connect();
    } catch (e) {
      debugPrint('Supabase initialization failed: $e');
    }
  }

  final aiRemoteDataSource = AiRemoteDataSource();
  final aiLocalDataSource = AiLocalDataSource();

  final aiRepository = AiRepositoryImpl(
    remoteDataSource: aiRemoteDataSource,
    localDataSource: aiLocalDataSource,
  );

  final appState = AppState(storageService);
  // document-store backend (SQLite vs local files) must be chosen before
  // any service loads its payloads
  await AppStorage.init(storageBackendFromName(appState.storageBackend));

  final analyzerProvider = AnalyzerProvider();
  // Inject appState before init: cache keys, profile filtering and
  // translation settings all read it during analysis.
  analyzerProvider.appState = appState;
  analyzerProvider.restoreLanguage(appState.learningLanguage);
  await analyzerProvider.init();

  // Feed layout settings into the shared LayoutConfig so every widget sees
  // them without needing Provider.
  _syncLayout(appState);
  appState.addListener(() => _syncLayout(appState));

  // Clipboard history: record copied text in the activity feed
  await HistoryService.instance.load();
  // OCR history: every recognized text from every source, the OCR
  // screen's transcriptions tab reads it
  await OcrHistoryService.instance.load();
  // clipboard manager (CopyQ-style store): the monitor pushes every
  // captured text/image into it, then the auto-search hooks run.
  await ClipboardManagerService.instance.load();
  final clipboardMonitor = ClipboardMonitorService.instance;
  clipboardMonitor.onClipboardChanged = (text) {
    ClipboardManagerService.instance.addText(text);
    analyzerProvider.searchWord(text);
  };
  // auto OCR for clipboard images: store, recognize, then search
  final ocrService = OcrService();
  await ocrService.initialize();
  clipboardMonitor.onClipboardImage = (imageBytes) async {
    await ClipboardManagerService.instance.addImage(imageBytes);
    try {
      final engine = OcrService.engineFromName(null);
      // 'auto' is preserved for the engines that detect it; the shared
      // rule in OcrService keeps this path and the OCR screen's identical
      final language = OcrService.languageForEngine(
        appState.ocrEngine,
        appState.ocrLanguage,
        fallback: appState.learningLanguage,
      );
      final result = await OcrDebugLog.instance.measure<OcrResult>(
        source: 'clipboard',
        engine: engine.name,
        language: language,
        run: () => ocrService.recognizeFromBytes(
          imageBytes,
          engine: engine,
          language: language,
        ),
        isSuccess: (r) => r.isSuccess,
        textOf: (r) => r.text,
        errorOf: (r) => r.error,
      );
      if (result.isSuccess) return result.text;
      return null;
    } catch (_) {
      return null;
    }
  };
  // popup dictionary: global yomichan-style lookup on any screen
  _setupPopupDictionary(appState, analyzerProvider);

  // live OCR: continuous screen capture -> OCR -> translation overlay.
  // The loop is driven by the persisted "live OCR enabled" setting and
  // follows the OCR engine / language settings while it runs.
  final liveOcrController = LiveOcrController();
  liveOcrController.attach(
    appState: appState,
    ocrService: ocrService,
    translationService: buildLiveOcrTranslationService(
      appState: appState,
      geminiApiKey: await SharedPreferences.getInstance().then(
        (p) => p.getString('geminiApiKey'),
      ),
    ),
    // the loop reports its own failures, so it needs the messages in
    // the UI language
    errorMessages: _liveOcrErrorMessages(appState.language),
  );

  // clipboard resume catch-up (mobile background listening)
  WidgetsBinding.instance.addObserver(
    _ClipboardResumeObserver(monitor: clipboardMonitor, appState: appState),
  );

  clipboardMonitor.startMonitoring(appState);
  // restart monitor when clipboard settings change
  appState.addListener(() {
    clipboardMonitor.restartMonitoring(appState);
  });

  // screenshots: restore registry, restart auto capture on its saved
  // interval, register global hotkeys for each capture kind
  ScreenshotService.instance.directoryOverride = appState.screenshotDirectory;
  await ScreenshotService.instance.load();
  // a directory change takes effect on the next capture
  appState.addListener(() {
    ScreenshotService.instance.directoryOverride = appState.screenshotDirectory;
  });

  Future<String?> ocrRunner(String path, {String source = 'clipboard'}) async {
    try {
      // honor the persisted OCR engine choice; ai falls back to the
      // platform default since the AI provider isn't wired into hotkeys
      var engine = OcrService.engineFromName(appState.ocrEngine);
      if (engine == OcrEngine.ai) engine = OcrService.engineFromName(null);
      if (appState.ocrApiEndpoint.isNotEmpty) {
        ocrService.apiEndpoint = appState.ocrApiEndpoint;
      }
      // 'auto' is preserved for the engines that detect it; the shared
      // rule in OcrService keeps this path and the OCR screen's identical
      final language = OcrService.languageForEngine(
        appState.ocrEngine,
        appState.ocrLanguage,
        fallback: appState.learningLanguage,
      );
      final result = await OcrDebugLog.instance.measure<OcrResult>(
        source: source,
        engine: engine.name,
        language: language,
        run: () => ocrService.recognizeFromFile(
          path,
          engine: engine,
          language: language,
          apiKey: appState.ocrApiKey,
        ),
        isSuccess: (r) => r.isSuccess,
        textOf: (r) => r.text,
        errorOf: (r) => r.error,
        imagePath: path,
      );
      if (result.isSuccess && result.text.trim().isNotEmpty) {
        // the same history the OCR screen's transcriptions tab reads,
        // so hotkey results are not invisible to it
        OcrHistoryService.instance.recordResult(
          text: result.text,
          engine: engine.name,
          language: language,
          source: source,
          imagePath: path,
        );
      }
      return result.isSuccess ? result.text : null;
    } catch (e) {
      return null;
    }
  }

  /// Translate OCR text into the UI language. The learning language is
  /// the source, not the target: translating ja -> ja returned the
  /// input unchanged.
  Future<String?> translateOcrText(String text) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final service = buildLiveOcrTranslationService(
        appState: appState,
        geminiApiKey: prefs.getString('geminiApiKey'),
      );
      var source = appState.ocrLanguage;
      if (source.isEmpty || source == 'auto') {
        source = appState.learningLanguage;
      }
      var target = appState.language.isEmpty ? 'en' : appState.language;
      if (source == target) source = 'auto';
      final result = await service.translate(
        TranslationRequest(
          sourceText: text,
          sourceLanguage: source,
          targetLanguage: target,
        ),
      );
      return result.fullTranslation;
    } catch (_) {
      return null;
    }
  }

  /// OCR + optional translation + optional clipboard copy for one
  /// captured item. Auto capture uses it when auto OCR is enabled.
  Future<void> processCapturedItem(ScreenshotItem item) async {
    if (!appState.screenshotAutoOcr) return;
    final path = await ScreenshotService.instance.materializePath(item);
    if (path == null) return;
    final text = await ocrRunner(path, source: 'auto');
    if (text == null || text.trim().isEmpty) return;
    var stored = text.trim();
    if (appState.screenshotAutoTranslate) {
      final translated = await translateOcrText(stored);
      if (translated != null && translated.trim().isNotEmpty) {
        stored = translated.trim();
      }
    }
    ScreenshotService.instance.setOcrText(item.id, stored);
    if (appState.screenshotCopyOcrText) {
      await Clipboard.setData(ClipboardData(text: stored));
    }
  }

  Future<void> copyImageRunner(String path) async {
    final bytes = await File(path).readAsBytes();
    await ImageClipboardService.copyPng(bytes);
  }

  Future<void> copyTextRunner(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  ScreenshotKind autoCaptureKind() => appState.screenshotAutoUseRegion
      ? ScreenshotKind.previousRegion
      : ScreenshotKind.fullscreen;

  Future<void> startAutoCaptureFromSettings() async {
    final seconds = appState.screenshotAutoIntervalSec;
    if (seconds <= 0) return;
    ScreenshotService.instance.startAutoCapture(
      intervalSeconds: seconds,
      kind: autoCaptureKind(),
      onCaptured: processCapturedItem,
    );
  }

  if (appState.screenshotAutoIntervalSec > 0) {
    await startAutoCaptureFromSettings();
  }
  if (!kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    Future<void> captureHotkey(ScreenshotKind kind) async {
      final item = await ScreenshotService.instance.captureWithPipeline(
        kind,
        autoOcr: appState.screenshotAutoOcr,
        copyOcrText: appState.screenshotCopyOcrText,
        copyImage: appState.screenshotCopyImage,
        autoTranslate: appState.screenshotAutoTranslate,
        ocrRunner: ocrRunner,
        copyImageRunner: copyImageRunner,
        copyTextRunner: copyTextRunner,
        translateRunner: translateOcrText,
      );
      if (item != null) {
        await desktopIPC.showNotification(
          title: 'Screenshot',
          body: 'Captured ${kind.name}',
        );
      }
    }

    desktopIPC.registerScreenshotHotkeys(
      onFullscreen: () => captureHotkey(ScreenshotKind.fullscreen),
      onMonitor: () => captureHotkey(ScreenshotKind.monitor),
      onWindow: () => captureHotkey(ScreenshotKind.window),
      onRegion: () => captureHotkey(ScreenshotKind.region),
      onPreviousRegion: () => captureHotkey(ScreenshotKind.previousRegion),
      onToggleAuto: () async {
        final current = appState.screenshotAutoIntervalSec;
        final next = current > 0 ? 0 : 10;
        appState.setScreenshotAutoIntervalSec(next);
        if (next > 0) {
          await startAutoCaptureFromSettings();
        } else {
          ScreenshotService.instance.stopAutoCapture();
        }
      },
    );

    // Ctrl+Shift+O = OCR the newest clipboard image (or the newest
    // screenshot when the clipboard has no image) and copy the
    // recognized text.
    desktopIPC.registerOcrHotkey(
      onOcr: () async {
        final manager = ClipboardManagerService.instance;
        await manager.load();
        ClipboardItem? imageEntry;
        for (final item in manager.items) {
          if (item.isImage) {
            imageEntry = item;
            break;
          }
        }
        // the temp dir is owned by this block and removed afterwards
        Directory? tempDir;
        String? path;
        try {
          if (imageEntry != null) {
            final bytes = await manager.readImageBytes(imageEntry);
            if (bytes != null) {
              tempDir = await Directory.systemTemp.createTemp('ocr_hotkey');
              final file = File('${tempDir.path}/clip.png');
              await file.writeAsBytes(bytes, flush: true);
              path = file.path;
            }
          } else {
            final shots = ScreenshotService.instance.items;
            if (shots.isNotEmpty) {
              path = await ScreenshotService.instance.materializePath(
                shots.first,
              );
            }
          }
          if (path == null) {
            await desktopIPC.showNotification(
              title: 'OCR',
              body: 'No image to recognize',
            );
            return;
          }
          final text = await ocrRunner(path);
          if (text != null && text.trim().isNotEmpty) {
            await Clipboard.setData(ClipboardData(text: text.trim()));
            await desktopIPC.showNotification(title: 'OCR', body: text.trim());
          } else {
            await desktopIPC.showNotification(
              title: 'OCR',
              body: 'No text recognized',
            );
          }
        } finally {
          if (tempDir != null) {
            try {
              await tempDir.delete(recursive: true);
            } catch (_) {
              // the OS cleans the temp dir eventually
            }
          }
        }
      },
    );
  }

  final aiProvider = AiProvider(aiRepository);
  await aiProvider.init();

  srsServiceLegacy = SRSService(storageService);
  await srsServiceLegacy.initialize();

  SupabaseProvider? supabaseProvider;
  SrsProvider? srsProvider;
  UserDataProvider? userDataProvider;
  final userProfileProvider = UserProfileProvider(
    ds: supabaseDataSource,
    syncService: syncService,
  );
  if (supabaseDataSource != null && srsServiceCore != null) {
    supabaseProvider = SupabaseProvider(
      supabaseService: supabaseService,
      syncService: syncService,
    );
    srsProvider = SrsProvider(
      srsService: srsServiceCore,
      supabaseDataSource: supabaseDataSource,
      syncService: syncService,
    );
    await srsProvider.init();
    userDataProvider = UserDataProvider(dataSource: supabaseDataSource);

    // Auto-sync saved words on startup and on local changes (debounced).
    void pushPulledWords(List<Map<String, dynamic>> rows) {
      for (final r in rows) {
        final w = r['word'] as String?;
        if (w != null) appState.addSavedWord(w, details: r);
      }
    }

    Future<void> runSync() async {
      final words = <Map<String, dynamic>>[
        for (final w in appState.savedWords)
          <String, dynamic>{'word': w, ...?appState.savedWordsDetails[w]},
      ];
      final missing = await userDataProvider!.syncSavedWords(words);
      pushPulledWords(missing);
    }

    // Initial sync, then debounce on saved-words changes.
    unawaited(runSync());
    Timer? debounce;
    int lastWordsLen = appState.savedWords.length;
    appState.addListener(() {
      final len = appState.savedWords.length;
      if (len != lastWordsLen) {
        lastWordsLen = len;
        debounce?.cancel();
        debounce = Timer(const Duration(seconds: 5), runSync);
      }
    });

    // Realtime: when another device writes a saved word, pull it down.
    syncService.onSavedWordsChange((table, newRow, oldRow) {
      if (newRow != null) {
        final w = newRow['word'] as String?;
        if (w != null && !appState.savedWords.contains(w)) {
          appState.addSavedWord(w, details: newRow);
        }
      }
    });

    // Realtime: history items recorded on another device add themselves to
    // the local history feed.
    syncService.onSeenWordsChange((table, newRow, oldRow) {
      final word = newRow?['word'] as String?;
      if (word != null &&
          word.isNotEmpty &&
          !HistoryService.instance.items.any(
            (i) => i.category == HistoryCategory.word && i.title == word,
          )) {
        HistoryService.instance.record(
          HistoryCategory.word,
          word,
          subtitle: 'synced',
        );
      }
    });
  }

  // profile loads from local prefs + pulls from Supabase when available
  await userProfileProvider.init();

  // CLI ↔ app bridge: a Unix socket the `lang ipc` command talks to.
  // Started last so every handler has its provider ready.
  _setupSocketIpc(analyzerProvider, appState, desktopIPC);

  // Chinese segmentation and ruby read from the bundled lexicon. Load
  // it before the first frame so the first Chinese line already has
  // word boundaries; failure is non-fatal (the loader logs and the
  // tokenizer falls back to script runs).
  await ChineseDictionary.instance.ensureLoaded();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: appState),
        ChangeNotifierProvider.value(value: analyzerProvider),
        ChangeNotifierProvider.value(value: aiProvider),
        ChangeNotifierProvider.value(value: srsServiceLegacy),
        ChangeNotifierProvider.value(value: userProfileProvider),
        ChangeNotifierProvider.value(value: liveOcrController),
        if (supabaseProvider != null)
          ChangeNotifierProvider.value(value: supabaseProvider),
        if (srsProvider != null)
          ChangeNotifierProvider.value(value: srsProvider),
        if (userDataProvider != null)
          ChangeNotifierProvider.value(value: userDataProvider),
      ],
      child: LangApp(
        analyzerProvider: analyzerProvider,
        liveOcrController: liveOcrController,
      ),
    ),
  );
}

/// Register the CLI commands and start the socket server. Called once,
/// after all providers are initialized, just before [runApp].
void _setupSocketIpc(
  AnalyzerProvider analyzer,
  AppState appState,
  DesktopIPCService desktopIPC,
) {
  final ipc = SocketIpcService.instance;

  ipc.register(
    IpcCommands.ping,
    (_) async => {'pong': true, 'version': ipcVersion},
  );

  ipc.register(IpcCommands.lookup, (args) async {
    final word = args['word']?.toString().trim() ?? '';
    if (word.isEmpty) throw ArgumentError('missing "word"');
    final lang = args['lang']?.toString().trim();
    final previous = analyzer.currentLanguage;
    if (lang != null && lang.isNotEmpty) analyzer.setLanguage(lang);
    try {
      final results = await analyzer.lookupWordDirect(word);
      return results
          .map(
            (r) => {
              'term': r.entry.term,
              'reading': r.entry.reading,
              'definitions': r.entry.definitions,
              'dictionary': r.dictionary?.name ?? '',
              'tags': r.entry.tags,
            },
          )
          .toList();
    } finally {
      if (lang != null && lang.isNotEmpty) analyzer.setLanguage(previous);
    }
  });

  ipc.register(IpcCommands.analyze, (args) async {
    final text = args['text']?.toString() ?? '';
    if (text.trim().isEmpty) throw ArgumentError('missing "text"');
    final lang = args['lang']?.toString().trim();
    final previous = analyzer.currentLanguage;
    if (lang != null && lang.isNotEmpty) analyzer.setLanguage(lang);
    try {
      await analyzer.analyzeText(text);
    } finally {
      if (lang != null && lang.isNotEmpty) analyzer.setLanguage(previous);
    }
    return {
      'sentences': analyzer.sentenceCount,
      'words': analyzer.analyzedWords.length,
      'unique': analyzer.analysisStats.uniqueWords,
      'tokens': analyzer.analysisStats.totalWordTokens,
    };
  });

  ipc.register(
    IpcCommands.status,
    (_) async => {
      'running': true,
      'version': ipcVersion,
      'language': appState.learningLanguage,
      'route': MainNavigationShell.currentRouteForIpc(),
      'loading': analyzer.isLoading,
      'words': analyzer.analyzedWords.length,
      'sentences': analyzer.sentenceCount,
    },
  );

  ipc.register(IpcCommands.show, (_) async {
    desktopIPC.showWindow();
    return {'shown': true};
  });

  ipc.register(IpcCommands.quit, (_) async {
    // Let the response flush before terminating the process.
    Future<void>.delayed(const Duration(milliseconds: 250), () => exit(0));
    return {'quitting': true};
  });

  // Test/automation bridge: capture through the same service the app's
  // screenshot hotkeys use, so CLI captures match what the app sees.
  ipc.register(IpcCommands.screenshot, (args) async {
    final rawPath = args['path']?.toString().trim() ?? '';
    if (rawPath.isEmpty) throw ArgumentError('missing "path"');
    final kindName = args['kind']?.toString().trim() ?? 'window';
    final kind = ScreenshotKind.values.firstWhere(
      (k) => k.name == kindName,
      orElse: () => ScreenshotKind.window,
    );
    final monitor = (args['monitor'] as num?)?.toInt() ?? 0;
    final bytes = await ScreenshotService.instance.captureTransient(
      kind,
      monitor: monitor,
    );
    if (bytes == null) throw StateError('screenshot capture failed');
    final file = File(rawPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return {'path': file.path, 'bytes': bytes.length, 'kind': kind.name};
  });

  ipc.register(IpcCommands.navigate, (args) async {
    final route = args['route']?.toString().trim() ?? '';
    if (route.isEmpty) throw ArgumentError('missing "route"');
    if (navIndexOfRoute(route) < 0) {
      throw ArgumentError('unknown route "$route"');
    }
    final action = args['action']?.toString().trim();
    MainNavigationShell.navigateForIpc(route, action: action);
    return {'route': route, 'action': action ?? ''};
  });

  unawaited(ipc.start());
}

/// The messages the live-OCR loop reports its own failures with, in
/// the UI language.
LiveOcrErrorMessages _liveOcrErrorMessages(String languageCode) {
  final l10n = lookupAppLocalizations(Locale(languageCode));
  return LiveOcrErrorMessages(
    notConfigured: l10n.liveOcrNotConfigured,
    captureFailed: l10n.liveOcrCaptureFailed,
    ocrFailed: l10n.liveOcrOcrFailed,
  );
}

/// Feed AppState layout settings into the global LayoutConfig.
void _syncLayout(AppState a) {
  LayoutConfig.instance.update(
    mode: switch (a.layoutMode) {
      'mobile' => LayoutMode.mobile,
      'tablet' => LayoutMode.tablet,
      'desktop' => LayoutMode.desktop,
      // 'centered' was removed (it capped the content width); fall back to auto
      _ => LayoutMode.auto,
    },
    paddingScale: a.paddingScale,
    marginScale: a.marginScale,
    borderRadiusScale: a.borderRadiusScale,
    borderWidthScale: a.borderWidthScale,
  );
}

/// Wire the global popup dictionary: config from app state,
/// lookup through the shared analyzer pipeline (yomichan lookup +
/// dictionary settings filtering), auto-anki + auto-copy actions.
/// Whether the popup's automatic Anki add is on.
bool _autoAnkiEnabled(PopupDictionaryConfig config) => config.autoAnki;

/// Auto-add the popup's word to Anki, silently.
///
/// The popup is already on screen when this runs, so a failure must not
/// cover the definition being read; it is logged instead.
Future<void> _popupAutoAnki(
  PopupDictionaryController controller,
  YomichanSearchResult result,
  PopupLookup lookup,
) async {
  try {
    final config = controller.config;
    final service = AnkiAddService()..configure(deck: config.ankiDeck);
    await service.add(
      AnkiNoteRequest(
        term: result.entry.term,
        reading: result.entry.reading,
        definition: result.entry.definitions.take(3).join('; '),
        sentence: lookup.sentence,
      ),
    );
  } catch (e) {
    debugPrint('popup auto-anki failed: $e');
  }
}

/// Add the popup's word to Anki and report the real outcome, with the
/// browser action after a successful add.
///
/// Returns the result so the caller can show the toast and, on success,
/// offer "Open in Anki browser" on the new note.
Future<AnkiAddResult> _popupManualAnki(
  PopupDictionaryController controller,
  YomichanSearchResult result,
  PopupLookup lookup,
) async {
  final config = controller.config;
  final service = AnkiAddService()..configure(deck: config.ankiDeck);
  return service.add(
    AnkiNoteRequest(
      term: result.entry.term,
      reading: result.entry.reading,
      definition: result.entry.definitions.take(3).join('; '),
      sentence: lookup.sentence,
    ),
  );
}

void _setupPopupDictionary(AppState appState, AnalyzerProvider analyzer) {
  final controller = PopupDictionaryController.instance;
  controller.config = appState.popupDictionaryConfig;
  controller.currentLearningLanguage = appState.learningLanguage;
  controller.activeProfileName = appState.currentProfile;

  // profile alternation: follow the active SRS profile name
  appState.addListener(() {
    controller.updateConfig(appState.popupDictionaryConfig);
    controller.currentLearningLanguage = appState.learningLanguage;
    controller.activeProfileName = appState.currentProfile;
    // the video tab's modifier-free hover follows the setting, so
    // toggling it takes effect without leaving the screen
    if (controller.routeName == 'video') {
      controller.plainHoverEnabled = appState.showHoverDefinitions;
    }
  });

  // modifier keys feed the shift/ctrl/alt/meta hover triggers
  HardwareKeyboard.instance.addHandler((event) {
    final map = <PhysicalKeyboardKey, PopupExtraModifier>{
      PhysicalKeyboardKey.shiftLeft: PopupExtraModifier.shift,
      PhysicalKeyboardKey.shiftRight: PopupExtraModifier.shift,
      PhysicalKeyboardKey.controlLeft: PopupExtraModifier.ctrl,
      PhysicalKeyboardKey.controlRight: PopupExtraModifier.ctrl,
      PhysicalKeyboardKey.altLeft: PopupExtraModifier.alt,
      PhysicalKeyboardKey.altRight: PopupExtraModifier.alt,
      PhysicalKeyboardKey.metaLeft: PopupExtraModifier.meta,
      PhysicalKeyboardKey.metaRight: PopupExtraModifier.meta,
    };
    for (final entry in map.entries) {
      if (event.physicalKey == entry.key) {
        controller.onModifierKey(event is KeyDownEvent, entry.value);
        // hover triggers need the current position re-evaluated;
        // the next hover event handles that
        break;
      }
    }
    return false;
  });

  controller.lookupBuilder = (context, lookup) async {
    final config = controller.config;
    final candidates = JapaneseGrammar.popupLookupCandidates(
      lookup.term,
      detectCompounds: config.detectCompounds,
      detectConjugations: config.detectConjugations,
    );
    for (final candidate in candidates) {
      final results = await analyzer.lookupWordDirect(candidate);
      if (results.isEmpty) continue;
      if (results.firstOrNull == null) continue;

      var result = results.first;
      // A compound without its own dictionary entry resolves to a
      // shorter prefix, whose reading describes only part of the
      // scanned text. Rebuild the reading from the parts so the popup
      // shows the reading of the whole term the user selected.
      if (candidate != lookup.term && result.entry.term != lookup.term) {
        final compound = await CompoundReading.build(lookup.term);
        if (compound != null && compound.isNotEmpty) {
          result = _withReading(result, compound);
        }
      }
      final shown = result;
      // Record the reading/definition the auto-anki note needs: the
      // controller keeps them so auto-adding does not re-look-up.
      controller.activeReading = shown.entry.reading;
      controller.activeDefinition = shown.entry.definitions.take(3).join('; ');
      return _PopupDictionaryBody(
        result: shown,
        sentence: lookup.sentence,
        onAnki: () => _autoAnkiEnabled(controller.config)
            ? _popupAutoAnki(controller, shown, lookup)
            : null,
        // The manual add reports the real outcome and offers the
        // browser, through the same shared service.
        onAnkiRequested: () async =>
            _popupManualAnki(controller, shown, lookup),
      );
    }
    return null;
  };
}

/// A copy of [result] whose entry carries [reading].
///
/// The entry is immutable, so the copy is built from its fields.
YomichanSearchResult _withReading(YomichanSearchResult result, String reading) {
  final entry = result.entry;
  return YomichanSearchResult(
    entry: DictionaryEntry(
      id: entry.id,
      dictionaryId: entry.dictionaryId,
      term: entry.term,
      reading: reading,
      definitionTags: entry.definitionTags,
      rules: entry.rules,
      popularity: entry.popularity,
      definitions: entry.definitions,
      sequence: entry.sequence,
      termTags: entry.termTags,
      audioUrl: entry.audioUrl,
      imageUrl: entry.imageUrl,
      imageCaption: entry.imageCaption,
    ),
    dictionary: result.dictionary,
    pitches: result.pitches,
    tones: result.tones,
    frequencies: result.frequencies,
  );
}

/// Compact popup body for a dictionary result.
class _PopupDictionaryBody extends StatefulWidget {
  final YomichanSearchResult result;
  final String sentence;

  /// Fires once when the popup opens, for the automatic add.
  final VoidCallback? onAnki;

  /// The explicit add: reports the outcome and can offer the browser.
  final Future<AnkiAddResult> Function()? onAnkiRequested;

  const _PopupDictionaryBody({
    required this.result,
    required this.sentence,
    this.onAnki,
    this.onAnkiRequested,
  });

  @override
  State<_PopupDictionaryBody> createState() => _PopupDictionaryBodyState();
}

class _PopupDictionaryBodyState extends State<_PopupDictionaryBody> {
  @override
  void initState() {
    super.initState();
    // fire-and-forget: auto-anki runs once when the popup is shown
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onAnki?.call());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = widget.result;
    final entry = result.entry;
    final appState = Provider.of<AppState>(context, listen: false);
    final popupConfig = PopupDictionaryController.instance.config;
    final fontScale = popupConfig.fontScale.clamp(0.5, 2.0);
    final reading = _displayReading(entry.term, entry.reading, popupConfig);
    // The headword must never wrap one character per line. A long
    // term in a narrow popup has no room to break, and Flutter's CJK
    // line breaking falls back to a character break. The headword
    // therefore gets its own line and never shares a row with the
    // reading, so it can use the popup's full width.
    final headword = SelectableText(
      entry.term,
      maxLines: 1,
      style: TextStyle(
        fontSize: fs(context, 20, 'kanji') * fontScale,
        fontWeight: FontWeight.bold,
        color: theme.colorScheme.onSurface,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        headword,
        if (reading != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText(
              reading,
              maxLines: 1,
              style: TextStyle(
                fontSize: fs(context, 12, 'words') * fontScale,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ),
        if (entry.definitions.isNotEmpty) ...[
          const SizedBox(height: 6),
          Flexible(
            child: SingleChildScrollView(
              child: StructuredDefinition(
                definition: entry.definitions.first,
                fontSize: (12 * fontScale).roundToDouble(),
                // popup: theme colors — dictionary accent colors don't
                // paint every letter red
                optionsOverride: appState.dictionaryDisplayOptions.copy()
                  ..respectContentColors = false,
              ),
            ),
          ),
        ],
        if (popupConfig.showSentence && widget.sentence.isNotEmpty) ...[
          const SizedBox(height: 6),
          SelectableText(
            widget.sentence,
            maxLines: 2,
            style: TextStyle(
              fontSize: fs(context, 10, 'ui') * fontScale,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            ),
          ),
        ],
        // Explicit add: reports what Anki actually did, and offers the
        // browser on the new note after a success. Never claims a card
        // was added when it was not.
        if (widget.onAnkiRequested != null) ...[
          const SizedBox(height: 8),
          _buildAnkiRow(theme, fontScale),
        ],
      ],
    );
  }

  /// The Anki row: the add button, or the browser button after a
  /// successful add.
  Widget _buildAnkiRow(ThemeData theme, double fontScale) {
    final anki = widget.onAnkiRequested;
    if (anki == null) return const SizedBox.shrink();
    final added = _lastAddResult;
    if (added != null && added.isAdded) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, size: 14, color: Colors.green),
          const SizedBox(width: 6),
          SelectableText(
            'Added to Anki',
            style: TextStyle(fontSize: fs(context, 10, 'ui') * fontScale),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            icon: const Icon(Icons.open_in_new, size: 14),
            label: Text(
              'Open in Anki browser',
              style: TextStyle(fontSize: fs(context, 10, 'ui') * fontScale),
            ),
            onPressed: _openInAnkiBrowser,
          ),
        ],
      );
    }
    return SizedBox(
      height: 30,
      child: FilledButton.tonalIcon(
        icon: const Icon(Icons.add, size: 14),
        label: Text(
          'Add to Anki',
          style: TextStyle(fontSize: fs(context, 11, 'ui') * fontScale),
        ),
        onPressed: _adding ? null : () => _addToAnki(anki),
      ),
    );
  }

  AnkiAddResult? _lastAddResult;
  bool _adding = false;

  /// Add through the shared service and show the true outcome.
  Future<void> _addToAnki(Future<AnkiAddResult> Function() add) async {
    setState(() => _adding = true);
    final result = await add();
    if (!mounted) return;
    setState(() {
      _adding = false;
      _lastAddResult = result;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.isFailure ? Colors.red.shade700 : null,
        action: result.isAdded
            ? SnackBarAction(label: 'Open', onPressed: _openInAnkiBrowser)
            : null,
      ),
    );
  }

  /// Open the Anki browser on the note just added.
  Future<void> _openInAnkiBrowser() async {
    final result = _lastAddResult;
    final noteId = result?.noteId;
    if (noteId == null) return;
    final controller = PopupDictionaryController.instance;
    final service = AnkiAddService()
      ..configure(deck: controller.config.ankiDeck);
    final opened = await service.openBrowser(
      deck: controller.config.ankiDeck,
      noteId: noteId,
    );
    if (!mounted) return;
    if (!opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the Anki browser')),
      );
    }
  }

  /// The reading to show in the popup header, or null when none should
  /// be shown.
  ///
  /// A kana-only term (no kanji) has the same text as its reading, so
  /// showing it repeats the word. That is only useful when the reading
  /// is rendered in romaji, where the kana and its romaji differ — so
  /// the kana-only reading follows the [readingDisplay] setting unless
  /// the user explicitly turned it on.
  static String? _displayReading(
    String term,
    String reading,
    PopupDictionaryConfig config,
  ) {
    if (!config.showReading || reading.isEmpty) return null;
    final kanaOnly = _isKanaOnly(term);
    if (kanaOnly && !config.showKanaOnlyReading) return null;
    if (config.readingDisplay == 'romaji') {
      return ScriptConverter.kanaToRomaji(reading);
    }
    return reading;
  }

  /// Whether [text] consists only of hiragana/katakana (no kanji, no
  /// latin, no other scripts).
  static bool _isKanaOnly(String text) {
    if (text.isEmpty) return false;
    for (final rune in text.runes) {
      final isKana =
          (rune >= 0x3040 && rune <= 0x309F) || // hiragana
          (rune >= 0x30A0 && rune <= 0x30FF) || // katakana
          (rune >= 0xFF66 && rune <= 0xFF9D); // halfwidth kana
      if (!isKana) return false;
    }
    return true;
  }
}

class LangApp extends StatelessWidget {
  const LangApp({
    super.key,
    required this.analyzerProvider,
    required this.liveOcrController,
  });

  final AnalyzerProvider analyzerProvider;
  final LiveOcrController liveOcrController;

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF7C3AED);

    return Consumer<AppState>(
      builder: (context, appState, child) {
        // Map the user's language preference to a locale we have UI
        // translations for (en, es, ja, zh). Falls back to English.
        final uiLocale = switch (appState.language) {
          'ja' => const Locale('ja'),
          'zh' => const Locale('zh'),
          'es' => const Locale('es'),
          _ => const Locale('en'),
        };

        // UI chrome scale: box paddings, bar heights, icon and label
        // sizes grow with the same font multiplier the text uses, so
        // touch targets and boxes keep pace with large font settings
        // (high-DPI phones, accessibility zoom).
        final uiScale = (appState.fontSizeMultiplier * appState.fontSettings.ui)
            .clamp(1.0, 2.5);
        double ui(double v) => v * uiScale;

        return PopupDictionaryScope(
          child: AppContextMenuScope(
            // Right-click outside a text field opens the app's own
            // menu (look up / copy the word under the cursor).
            child: MaterialApp(
              onGenerateTitle: (context) =>
                  AppLocalizations.of(context)!.appTitle,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: uiLocale,
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                useMaterial3: true,
                brightness: Brightness.dark,
                colorScheme:
                    ColorScheme.fromSeed(
                      seedColor: seedColor,
                      brightness: Brightness.dark,
                      surface: const Color(0xFF1C1B1F),
                    ).copyWith(
                      primary: const Color(0xFF8B5CF6),
                      secondary: const Color(0xFFA78BFA),
                      tertiary: const Color(0xFF06B6D4),
                      surfaceContainerHighest: const Color(0xFF2D2B33),
                    ),
                scaffoldBackgroundColor: const Color(0xFF1C1B1F),
                textTheme: const TextTheme(
                  headlineLarge: TextStyle(
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.5,
                  ),
                  headlineMedium: TextStyle(
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                  ),
                  titleLarge: TextStyle(fontWeight: FontWeight.w600),
                  titleMedium: TextStyle(fontWeight: FontWeight.w500),
                  bodyLarge: TextStyle(height: 1.5),
                  bodyMedium: TextStyle(height: 1.4),
                ),
                cardTheme: CardThemeData(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  margin: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 0,
                  ),
                  color: const Color(0xFF2D2B33),
                ),
                appBarTheme: const AppBarTheme(
                  centerTitle: false,
                  elevation: 0,
                  backgroundColor: Color(0xFF1C1B1F),
                  titleTextStyle: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                  ),
                ),
                inputDecorationTheme: InputDecorationTheme(
                  filled: true,
                  fillColor: const Color(0xFF2D2B33),
                  // text boxes grow with the font scale so text never
                  // overflows and tap targets keep pace
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: ui(16),
                    vertical: ui(14),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: Color(0xFF8B5CF6),
                      width: 2,
                    ),
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: Color(0xFFEF4444),
                      width: 1,
                    ),
                  ),
                  hintStyle: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                  ),
                ),
                elevatedButtonTheme: ElevatedButtonThemeData(
                  style: ElevatedButton.styleFrom(
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 24,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    backgroundColor: const Color(0xFF8B5CF6),
                    foregroundColor: Colors.white,
                  ),
                ),
                outlinedButtonTheme: OutlinedButtonThemeData(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 24,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    side: const BorderSide(color: Color(0xFF8B5CF6)),
                  ),
                ),
                textButtonTheme: TextButtonThemeData(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 16,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                chipTheme: ChipThemeData(
                  backgroundColor: const Color(0xFF2D2B33),
                  selectedColor: const Color(0xFF8B5CF6).withValues(alpha: 0.3),
                  labelStyle: const TextStyle(fontSize: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                floatingActionButtonTheme: FloatingActionButtonThemeData(
                  elevation: 2,
                  backgroundColor: const Color(0xFF8B5CF6),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                navigationBarTheme: NavigationBarThemeData(
                  elevation: 0,
                  // taller bar with scaled labels/icons: readable at large
                  // font scales and high-DPI screens
                  height: ui(70),
                  backgroundColor: const Color(0xFF1C1B1F),
                  indicatorColor: const Color(
                    0xFF8B5CF6,
                  ).withValues(alpha: 0.2),
                  iconTheme: WidgetStateProperty.resolveWith(
                    (states) => IconThemeData(
                      size: ui(24),
                      color: states.contains(WidgetState.selected)
                          ? const Color(0xFF8B5CF6)
                          : Colors.white.withValues(alpha: 0.6),
                    ),
                  ),
                  labelTextStyle: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return TextStyle(
                        fontSize: ui(12),
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF8B5CF6),
                      );
                    }
                    return TextStyle(
                      fontSize: ui(12),
                      color: Colors.white.withValues(alpha: 0.6),
                    );
                  }),
                ),
                dividerTheme: DividerThemeData(
                  color: Colors.white.withValues(alpha: 0.08),
                  thickness: 1,
                  space: 1,
                ),
                snackBarTheme: SnackBarThemeData(
                  backgroundColor: const Color(0xFF2D2B33),
                  contentTextStyle: const TextStyle(color: Colors.white),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  behavior: SnackBarBehavior.floating,
                ),
                dialogTheme: DialogThemeData(
                  backgroundColor: const Color(0xFF2D2B33),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  titleTextStyle: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                bottomSheetTheme: const BottomSheetThemeData(
                  backgroundColor: Color(0xFF2D2B33),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(20),
                    ),
                  ),
                ),
                listTileTheme: ListTileThemeData(
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: ui(16),
                    vertical: ui(4),
                  ),
                  minLeadingWidth: 24,
                ),
                iconTheme: IconThemeData(size: ui(22), color: Colors.white70),
              ),
              navigatorObservers: [PopupRouteObserver()],
              home: MainNavigationShell(liveOcrController: liveOcrController),
              // Global text zoom (ctrl+scroll, pinch) wraps every route.
              // Layout is deliberately not width-capped: content fills
              // the window.
              builder: (context, child) {
                if (child == null) return const SizedBox.shrink();
                return FontZoomScope(
                  // three-finger tap saves the analyzer's selected word —
                  // the provider is a ChangeNotifier already in scope here
                  onThreeFingerTap: () {
                    final word = analyzerProvider.selectedWord;
                    if (word != null) {
                      analyzerProvider.saveWord(word.word);
                    }
                  },
                  child: child,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Intent for the screen-wide search shortcut.
class _OpenGlobalSearchIntent extends Intent {
  const _OpenGlobalSearchIntent();
}

class MainNavigationShell extends StatefulWidget {
  const MainNavigationShell({super.key, required this.liveOcrController});

  /// Drives the continuous live-OCR overlay.
  final LiveOcrController liveOcrController;

  /// IPC navigation is routed through the mounted shell instead of a
  /// global Navigator key: the shell owns the screen index.
  static _MainNavigationShellState? _ipcShell;
  static String? _pendingIpcRoute;
  static String? _pendingIpcAction;

  static String currentRouteForIpc() =>
      _ipcShell?._primaryRoute ?? _pendingIpcRoute ?? '';

  /// Open [route] in the side pane from a screen that has no shell
  /// context (the speech expand button, for one): the same call the
  /// split-pane launcher makes.
  static void openSplitForScreen(String route) {
    final shell = _ipcShell;
    if (shell == null) return;
    shell._openSplit(route);
  }

  /// The screen currently in the side pane, or null when no pane is open.
  ///
  /// A fullscreen route covers the whole shell, so the pane underneath
  /// would disappear. The speech screen reads this to redraw the pane
  /// beside its fullscreen transcript, keeping the user's split layout.
  static Widget? get activeSplitPane {
    final shell = _ipcShell;
    final route = shell?._splitRoute;
    if (shell == null || route == null) return null;
    return shell._screenFor(route);
  }

  static void navigateForIpc(String route, {String? action}) {
    final shell = _ipcShell;
    if (shell == null) {
      // The socket opens just before runApp(); a fast CLI can navigate
      // before the shell mounts. Replay the request once it exists.
      _pendingIpcRoute = route;
      _pendingIpcAction = action;
      return;
    }
    shell._navigateForIpc(route, action: action);
  }

  static void _flushPendingNavigation(_MainNavigationShellState shell) {
    final route = _pendingIpcRoute;
    final action = _pendingIpcAction;
    _pendingIpcRoute = null;
    _pendingIpcAction = null;
    if (route != null) shell._navigateForIpc(route, action: action);
  }

  @override
  State<MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<MainNavigationShell> {
  /// The app window wrapped in a RepaintBoundary so the in-process
  /// screenshot backend can render it to PNG.
  ///
  /// This is what makes screenshots work inside the Flatpak sandbox:
  /// the frame comes out of the widget tree, so no maim/scrot/import,
  /// no display access, and no host-filesystem permission are needed.
  /// Desktop-wide captures still need the X11 tools or the portal.
  final GlobalKey _windowBoundaryKey = ScreenshotService.windowBoundaryKey;

  int _currentIndex = 0;

  /// Screens whose State survives being scrolled away or uncovered.
  ///
  /// Caching widget *instances* does not keep State: a widget left out
  /// of the tree is disposed, and its State with it — a live recording
  /// and the session's segments went with it every time the bottom bar
  /// switched screens. An [Offstage] keep-alive instead keeps the
  /// element mounted (so State, controllers, scroll positions and the
  /// capture service subscription survive) while hiding it from
  /// layout, paint and hit-testing.
  ///
  /// Bounded to the visited destinations: an app with every screen
  /// kept alive would pay for all of them, and the ones never opened
  /// cost nothing until they are.
  final Set<String> _keptAlive = <String>{};

  /// The screen for [route], built once per route.
  Widget _screenFor(String route) {
    return _screenCache.putIfAbsent(route, () {
      _keptAlive.add(route);
      for (final d in _destinations) {
        if (d.route == route) return d.screen;
      }
      final split = splitPaneDestination(route);
      if (split != null) return split.screen;
      return const SizedBox.shrink();
    });
  }

  final Map<String, Widget> _screenCache = {};

  /// Routes opened at least once, minus the ones currently on screen.
  ///
  /// These are the panes that must stay mounted while the user is
  /// elsewhere: a live recording, a half-typed analysis box and a
  /// scroll position are all State that outlives the visit. Routes
  /// never opened are excluded, so starting the app still builds one
  /// screen.
  List<String> get _hiddenRoutes => _keptAlive
      .where((route) => route != _primaryRoute && route != _splitRoute)
      .toList(growable: false);

  /// Route shown in the optional side pane. null means single-pane mode.
  String? _splitRoute;

  /// Width of the side pane on wide layouts. Narrow layouts use an
  /// overlay drawer with a clamped fraction of the viewport instead.
  double _splitWidth = _defaultSplitWidth;

  /// The pane width a fresh split opens with, restored by
  /// double-clicking the divider.
  static const double _defaultSplitWidth = 360;

  /// Which pane the popup-dictionary scope currently applies to.
  bool _secondaryFocused = false;

  /// One-shot setup for IPC-driven SRS add-card capture.
  bool _srsOpenAddCard = false;

  /// True while the screen-wide search overlay is open.
  bool _searchOpen = false;

  String get _primaryRoute => _destinations[_currentIndex].route;

  NavDestination? get _splitDestination =>
      _splitRoute == null ? null : splitPaneDestination(_splitRoute!);

  /// The navigation destinations: one entry per screen, in order.
  /// The bottom bar renders this list, so the bar and the screen
  /// order can never drift apart (they used to be two parallel lists
  /// with different lengths, which scrambled every index after 2).
  List<NavDestination> get _destinations => navDestinations;

  /// Route names for the popup dictionary screen scope filter.
  List<String> get _routeNames =>
      _destinations.map((d) => d.route).toList(growable: false);

  @override
  void initState() {
    super.initState();
    MainNavigationShell._ipcShell = this;
    // open on the configured default screen (a stale index from an
    // older build falls back to the first screen)
    final saved = context.read<AppState>().defaultScreenIndex;
    if (saved >= 0 && saved < _destinations.length) _currentIndex = saved;
    _syncPopupRoute(_currentIndex);
    unawaited(_setupDesktopIPC());
    // switch to Video when WhisperSubs hands off a video
    context.read<AppState>().videoNavRequest.addListener(() {
      final req = context.read<AppState>().videoNavRequest.value;
      if (req == true) {
        context.read<AppState>().videoNavRequest.value = null;
        _goToRoute('video');
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) MainNavigationShell._flushPendingNavigation(this);
    });
  }

  @override
  void dispose() {
    if (MainNavigationShell._ipcShell == this) {
      MainNavigationShell._ipcShell = null;
    }
    super.dispose();
  }

  /// Index of the destination with [route], or -1.
  int _indexOfRoute(String route) => navIndexOfRoute(route);

  /// Navigate to the destination with [route] (no-op when unknown).
  void _goToRoute(String route) => _selectDestination(_indexOfRoute(route));

  void _navigateForIpc(String route, {String? action}) {
    // A modal bottom sheet sits above the shell, so changing the screen
    // underneath it would leave a stale SRS sheet covering the target.
    if (mounted) {
      final navigator = Navigator.of(context, rootNavigator: true);
      if (navigator.canPop()) navigator.popUntil((r) => r.isFirst);
    }
    _goToRoute(route);
    if (!mounted) return;
    setState(() {
      _srsOpenAddCard = route == 'srs' && action == 'add-card';
    });
  }

  void _selectDestination(int index) {
    if (index < 0 || index >= _destinations.length) return;
    final route = _destinations[index].route;
    // Never show the same widget in both panes: the two instances would
    // share static handoffs (pending queries, selected words) and behave
    // confusingly. Opening it as the main screen closes the side pane.
    final closesSplit = route == _splitRoute;
    if (mounted) {
      setState(() {
        _currentIndex = index;
        if (closesSplit) _splitRoute = null;
        _secondaryFocused = false;
        _srsOpenAddCard = false;
      });
    }
    _syncPopupRoute(index);
  }

  /// Open [route] in the side pane. Settings is included via
  /// [splitPaneDestinations] even though it is not a bottom-bar item.
  void _openSplit(String route) {
    if (route == _primaryRoute || splitPaneDestination(route) == null) return;
    if (!mounted) return;
    setState(() {
      _splitRoute = route;
      _secondaryFocused = true;
    });
    _syncPopupRouteForRoute(route);
  }

  void _closeSplit() {
    if (_splitRoute == null || !mounted) return;
    setState(() {
      _splitRoute = null;
      _secondaryFocused = false;
    });
    _syncPopupRouteForRoute(_primaryRoute);
  }

  /// Popup dictionary settings are per screen; keep them in step with
  /// whichever pane the user last touched.
  void _focusPane(String route) {
    if (_splitRoute == null) return;
    final secondary = route == _splitRoute;
    if (secondary == _secondaryFocused) return;
    setState(() => _secondaryFocused = secondary);
    _syncPopupRouteForRoute(secondary ? route : _primaryRoute);
  }

  void _openSettings() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
  }

  /// Screen-wide search: one overlay over the whole app, open from the
  /// top bar or Ctrl+K.
  ///
  /// It is a route rather than an in-tree widget so it covers the
  /// bottom bar too, which an AppBar action cannot reach.
  void _openGlobalSearch() {
    if (_searchOpen) return;
    _searchOpen = true;
    // The overlay closes itself three ways: its close button, the
    // shortcut, and the system back gesture. Clearing the flag in the
    // route's completion keeps all three from leaving the top bar and
    // Ctrl+K stale (the shell would still believe it was open).
    final navigator = Navigator.of(context);
    navigator
        .push(
          PageRouteBuilder<void>(
            opaque: false,
            barrierColor: Colors.black54,
            pageBuilder: (_, _, _) =>
                GlobalSearchOverlay(onClose: () => navigator.maybePop()),
          ),
        )
        .then((_) {
          if (mounted) _searchOpen = false;
        });
  }

  void _closeGlobalSearch() {
    if (!_searchOpen) return;
    _searchOpen = false;
    Navigator.of(context).maybePop();
  }

  void _toggleGlobalSearch() {
    if (_searchOpen) {
      _closeGlobalSearch();
    } else {
      _openGlobalSearch();
    }
  }

  void _syncPopupRoute(int index) => _syncPopupRouteForRoute(
    (index >= 0 && index < _routeNames.length) ? _routeNames[index] : '',
  );

  void _syncPopupRouteForRoute(String route) {
    final controller = PopupDictionaryController.instance;
    // hide popups that belong to the previous screen
    controller.onRouteChanged();
    // shellRoute rather than currentRouteName: the route observer owns
    // the top route's name, so a pushed page keeps its own scope and the
    // shell's value is restored when it pops.
    controller.shellRoute = route;
    _syncPlainHover();
  }

  /// The video tab offers a modifier-free hover definition: resting
  /// the pointer on a transcript word opens its reading. Every other
  /// screen keeps the configured trigger, so the plain hover stays off
  /// there.
  void _syncPlainHover() {
    final controller = PopupDictionaryController.instance;
    final appState = context.read<AppState>();
    final onVideo = controller.routeName == 'video';
    controller.plainHoverEnabled = onVideo && appState.showHoverDefinitions;
  }

  Future<void> _setupDesktopIPC() async {
    final desktopIPC = DesktopIPCService();
    if (!desktopIPC.isSupported) return;

    desktopIPC.onStudyRequested = () => _goToRoute('study');
    desktopIPC.onReaderRequested = () => _goToRoute('reader');
    desktopIPC.onQuitRequested = () {
      desktopIPC.dispose();
      exit(0);
    };

    desktopIPC.registerCommonHotkeys(
      onShowStudy: () => _goToRoute('study'),
      onShowReader: () => _goToRoute('reader'),
      onToggleWindow: () {
        desktopIPC.toggleWindow();
      },
    );

    // Ctrl+Shift+V = clipboard manager popup (CopyQ-style). The window
    // is brought forward first, so the popup still reaches the user
    // when the app sits in the tray.
    if (desktopIPC.isSupported) {
      await desktopIPC.registerHotkey(
        'clipboard_manager',
        HotKey(
          key: PhysicalKeyboardKey.keyV,
          modifiers: const [HotKeyModifier.control, HotKeyModifier.shift],
        ),
        () async {
          final ctx = context;
          if (!ctx.mounted) return;
          await desktopIPC.showWindow();
          if (!ctx.mounted) return;
          await showClipboardManagerPopup(ctx);
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The whole shell inside one RepaintBoundary: chrome (app bar, nav
    // bar) and body are a single window image.
    return RepaintBoundary(
      key: _windowBoundaryKey,
      // Screen-wide search opens from anywhere in the app, including
      // over the bottom bar.
      child: Shortcuts(
        shortcuts: <LogicalKeySet, Intent>{
          LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyK):
              const _OpenGlobalSearchIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            _OpenGlobalSearchIntent: CallbackAction<_OpenGlobalSearchIntent>(
              onInvoke: (_) => _toggleGlobalSearch(),
            ),
          },
          child: Scaffold(
            appBar: AppBar(
              toolbarHeight: 44,
              titleSpacing: 0,
              automaticallyImplyLeading: false,
              // chrome: the popup dictionary must not scan the app's own labels
              title: const PopupScanBlocker(child: UserBadge()),
              centerTitle: false,
              actions: [
                // Screen-wide search: an overlay over the whole app, so it
                // also covers the bottom bar.
                PopupScanBlocker(
                  child: IconButton(
                    tooltip: l10n.globalSearch,
                    icon: const Icon(Icons.search),
                    onPressed: _openGlobalSearch,
                  ),
                ),
                // Split-pane launcher: every nav screen plus Settings can be
                // docked beside the current screen without leaving this engine.
                PopupScanBlocker(
                  child: PopupMenuButton<String>(
                    icon: Icon(
                      _splitRoute == null
                          ? Icons.view_sidebar
                          : Icons.call_split,
                    ),
                    tooltip: l10n.splitPane,
                    onSelected: (route) {
                      if (route == '__close') {
                        _closeSplit();
                      } else {
                        _openSplit(route);
                      }
                    },
                    itemBuilder: (menuContext) => [
                      // Settings is the requested one-tap split target, so keep
                      // it pinned above the scrollable list of nav screens.
                      PopupMenuItem<String>(
                        value: 'settings',
                        child: PopupScanBlocker(
                          child: Row(
                            children: [
                              const Icon(Icons.settings, size: 18),
                              const SizedBox(width: 8),
                              Expanded(child: Text(l10n.settings)),
                              if (_splitRoute == 'settings')
                                const Icon(Icons.check, size: 18),
                            ],
                          ),
                        ),
                      ),
                      if (_splitRoute != null)
                        PopupMenuItem<String>(
                          value: '__close',
                          child: PopupScanBlocker(
                            child: Row(
                              children: [
                                const Icon(Icons.close, size: 18),
                                const SizedBox(width: 8),
                                Text(l10n.closeSplitPane),
                              ],
                            ),
                          ),
                        ),
                      PopupMenuItem<String>(
                        enabled: false,
                        child: PopupScanBlocker(
                          child: Text(
                            l10n.openInSplitPane,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                      for (final destination in splitPaneDestinations)
                        if (destination.route != 'settings')
                          PopupMenuItem<String>(
                            value: destination.route,
                            enabled: destination.route != _primaryRoute,
                            child: PopupScanBlocker(
                              child: Row(
                                children: [
                                  Icon(destination.icon, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _labelFor(destination, menuContext),
                                    ),
                                  ),
                                  if (_splitRoute == destination.route)
                                    const Icon(Icons.check, size: 18),
                                ],
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: l10n.settings,
                  icon: const Icon(Icons.settings),
                  onPressed: _openSettings,
                ),
              ],
            ),
            body: _buildBody(context),
            // chrome: nav labels are localized app strings, not study text
            bottomNavigationBar: PopupScanBlocker(
              child: BottomBar(
                currentIndex: _currentIndex,
                onDestinationSelected: _selectDestination,
                destinations: [
                  for (final d in _destinations)
                    DestinationEntry(
                      icon: d.icon,
                      label: _labelFor(d, context),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Body layout. On wide windows the two screens sit side by side with
  /// a drag handle; on phones the side pane becomes a right-hand drawer
  /// so neither pane is squeezed to an unusable width.
  Widget _buildBody(BuildContext context) {
    final primary = _primaryRoute == 'srs' && _srsOpenAddCard
        ? SRSScreen(openAddCard: true)
        : _screenFor(_primaryRoute);
    final splitDestination = _splitDestination;
    if (splitDestination == null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _pane(primary, _primaryRoute),
          // Every other destination the user has opened stays mounted
          // beneath the visible one: leaving the page keeps its State.
          for (final route in _hiddenRoutes)
            Offstage(
              offstage: true,
              child: KeyedSubtree(
                key: ValueKey('hidden_$route'),
                child: _pane(_screenFor(route), route),
              ),
            ),
          _buildLiveOcrOverlay(context),
        ],
      );
    }

    final width = MediaQuery.sizeOf(context).width;
    if (width >= 720) {
      final paneWidth = _clampPaneWidth(width);
      return Stack(
        fit: StackFit.expand,
        children: [
          Row(
            children: [
              Expanded(child: _pane(primary, _primaryRoute)),
              _buildSplitDivider(width),
              SizedBox(
                width: paneWidth,
                child: _pane(
                  _screenFor(splitDestination.route),
                  splitDestination.route,
                  secondary: true,
                ),
              ),
            ],
          ),
          for (final route in _hiddenRoutes)
            Offstage(
              offstage: true,
              child: KeyedSubtree(
                key: ValueKey('hidden_$route'),
                child: _pane(_screenFor(route), route),
              ),
            ),
          _buildLiveOcrOverlay(context),
        ],
      );
    }

    // Narrow layout: keep the current screen visible behind a scrim and
    // dock the chosen screen as an overlay drawer.
    final paneWidth = (width * 0.9).clamp(260.0, 460.0).toDouble();
    return Stack(
      fit: StackFit.expand,
      children: [
        _pane(primary, _primaryRoute),
        for (final route in _hiddenRoutes)
          Offstage(
            offstage: true,
            child: KeyedSubtree(
              key: ValueKey('hidden_$route'),
              child: _pane(_screenFor(route), route),
            ),
          ),
        Positioned.fill(
          child: GestureDetector(
            onTap: _closeSplit,
            child: Container(color: Colors.black54),
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: paneWidth,
          child: _pane(
            _screenFor(splitDestination.route),
            splitDestination.route,
            secondary: true,
          ),
        ),
        _buildLiveOcrOverlay(context),
      ],
    );
  }

  /// The draggable boundary between the two panes.
  ///
  /// Wide hit area even though the painted strip is thin: a 6px target
  /// is hard to grab, which is why panes never got resized in practice.
  /// Double-click restores the default width, since a pane dragged to
  /// its extremes otherwise leaves no way back.
  Widget _buildSplitDivider(double viewportWidth) {
    final theme = Theme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (details) {
          if (!mounted) return;
          setState(() {
            _splitWidth = _clampPaneWidth(
              viewportWidth,
              _splitWidth - details.delta.dx,
            );
          });
        },
        onDoubleTap: () {
          if (!mounted) return;
          setState(() => _splitWidth = _defaultSplitWidth);
        },
        child: Container(
          width: 12,
          color: theme.colorScheme.outlineVariant,
          child: Center(
            child: Container(
              width: 4,
              height: 40,
              decoration: BoxDecoration(
                color: theme.colorScheme.outline,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double _clampPaneWidth(double viewportWidth, [double? requested]) {
    // Leave enough room for the main pane and the drag handle.
    final max = (viewportWidth - 240).clamp(260.0, 720.0).toDouble();
    return (requested ?? _splitWidth).clamp(260.0, max).toDouble();
  }

  Widget _pane(Widget screen, String route, {bool secondary = false}) {
    return Listener(
      // A plain pointer listener: it does not swallow taps or scrolls,
      // it only tells the popup-dictionary scope which screen to use.
      onPointerDown: (_) => _focusPane(route),
      child: Stack(
        fit: StackFit.expand,
        children: [
          screen,
          if (secondary)
            Positioned(
              right: 8,
              top: 8,
              child: PopupScanBlocker(
                child: CircleAvatar(
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.surface.withValues(alpha: 0.9),
                  child: IconButton(
                    tooltip: AppLocalizations.of(context)!.closeSplitPane,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: _closeSplit,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The live-OCR overlay, drawn above the current screen.
  ///
  /// The overlay floats over the whole app, so it lives in the shell's
  /// stack rather than inside any one screen.
  Widget _buildLiveOcrOverlay(BuildContext context) {
    final controller = widget.liveOcrController;
    final appState = context.watch<AppState>();
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final error = controller.lastError;
        final text = controller.stableText;
        if (text == null && error == null) return const SizedBox.shrink();
        return LiveOcrOverlay(
          sourceText: text ?? '',
          translation: controller.stableTranslation,
          error: error,
          showTranslation: appState.liveOcrShowTranslation,
          fontSize: fs(context, 16, 'words'),
        );
      },
    );
  }

  /// Localized label for a destination.
  String _labelFor(NavDestination d, BuildContext context) =>
      d.resolveLabel(AppLocalizations.of(context)!);
}

/// Reads the clipboard as soon as the app returns to the foreground:
/// the closest a clipboard manager can get to background listening on
/// Android 10+ (only the focused app may read the clipboard).
class _ClipboardResumeObserver with WidgetsBindingObserver {
  _ClipboardResumeObserver({
    required ClipboardMonitorService monitor,
    required AppState appState,
  }) : _monitor = monitor,
       _appState = appState;

  final ClipboardMonitorService _monitor;
  final AppState _appState;
  DateTime _lastCatchUp = DateTime.now().subtract(const Duration(hours: 1));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // debounce: resumed can fire repeatedly on window focus changes
    final now = DateTime.now();
    if (now.difference(_lastCatchUp) < const Duration(seconds: 2)) return;
    _lastCatchUp = now;
    unawaited(_monitor.pollNow(_appState));
  }
}
