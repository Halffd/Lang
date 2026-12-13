import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:lang/presentation/widgets/app_context_menu.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import 'package:lang/core/services/audio_capture.dart';
import 'package:lang/core/services/audio_service.dart';
import 'package:lang/core/services/file_picker_service.dart';
import 'package:lang/main.dart' show MainNavigationShell;
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/core/services/label_service.dart';
import 'package:lang/core/services/speech_service.dart';
import 'package:lang/presentation/screens/reader/whisper_subs_tab.dart';
import 'package:lang/core/services/word_card_generator.dart';
import 'package:lang/data/datasources/local_translation_service.dart';
import 'package:lang/presentation/widgets/annotated_line.dart';
import 'package:lang/presentation/widgets/audio_devices_sheet.dart';
import 'package:lang/data/repositories/translation_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/translation_model.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/utils/font_scale.dart';

/// Speech-to-text tab for the reader screen: live mic recording in
/// chunks or one-shot file transcription through whisper-cli /
/// parakeet-cli, with language selection, auto translate,
/// side-by-side original/translation view, copy, sensitivity and a
/// session log.
typedef SpeechTranslationHandler =
    Future<String> Function(TranslationRequest request);

class SpeechTab extends StatefulWidget {
  const SpeechTab({
    super.key,
    this.service,
    this.cardGenerator,
    this.sessionsFile,
    this.translationHandler,
  });

  /// Overrides for tests and embedders with their own service boundaries.
  final SpeechService? service;
  final WordCardGenerator? cardGenerator;
  final File? sessionsFile;
  final SpeechTranslationHandler? translationHandler;

  @override
  State<SpeechTab> createState() => SpeechTabState();
}

/// The speech tab's state. Public so tests can drive it (add segments
/// without a live capture engine); the widget itself is the entry point.
class SpeechTabState extends State<SpeechTab> with WidgetsBindingObserver {
  SpeechService get _service => widget.service ?? SpeechService.instance;

  final List<SpeechSegment> _segments = [];
  bool _transcribing = false;
  bool _modelLoading = false;
  String? _error;
  SpeechEngine? _engine;
  String? _modelPath;

  // live mic sensitivity meter (mimiuchi-style test)
  bool _meterActive = false;
  double _meterLevel = 0;
  StreamSubscription<Duration>? _meterTimer;
  String _activeDevice = '';

  // searchable language list
  String _languageSearch = '';
  final _apiUrlCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  final _langSearchCtrl = TextEditingController();

  // fade-out timers per segment index
  final Map<int, Timer> _fadeTimers = {};
  final Set<int> _fadedSegments = {};

  /// Transcript edit mode: each row becomes a text field, so a
  /// recognition mistake can be corrected before copying, saving or
  /// generating cards.
  bool _editing = false;

  // named transcription sessions (mimiuchi log export)
  String _sessionName = '';
  List<String> _savedSessions = [];

  /// Session autosave tracks the content, not just the row count: a
  /// translation, edit, or card update must be persisted even when no
  /// new segment arrived.
  String _autoSessionName = '';
  int _contentVersion = 0;
  int _autoSavedContentVersion = 0;
  Timer? _autoSaveTimer;
  Future<void>? _autoSaveFlush;

  // TTS readback
  dynamic _tts; // AudioService lazily created

  AudioService get _audio => _tts ??= AudioService();

  final FocusNode _focusNode = FocusNode();

  /// Drives the transcription views (stacked and side-by-side share
  /// the same list position), and follows new segments while the user
  /// sits at the bottom of the list.
  final ScrollController _transcriptScroll = ScrollController();

  /// Regex/character-group filter for the transcript (persisted).
  final TextEditingController _filterCtrl = TextEditingController();

  bool _followTranscript = true;

  /// True when the transcript is scrolled away from the bottom, which
  /// is when the jump-to-latest button earns its space.
  bool _showJumpToLatest = false;

  /// Column shares for two- and three-panel side-by-side layouts.
  /// Three-panel drags preserve the third column while resizing the two
  /// columns adjacent to the grabbed divider.
  double _sideBySideSplit = 0.6;
  double _threeColumnLeft = 1 / 3;
  double _threeColumnTranslation = 1 / 3;

  // language list for whisper ('auto' + common codes)
  static const Map<String, String> _languages = {
    'auto': '',
    'ja': 'Japanese',
    'zh': 'Chinese',
    'ko': 'Korean',
    'en': 'English',
    'ru': 'Russian',
    'es': 'Spanish',
    'fr': 'French',
    'de': 'German',
    'pt': 'Portuguese',
    'it': 'Italian',
  };

  @override
  void initState() {
    super.initState();
    _loadSessions();
    _resolveEngine();
    // the capture device and the debug toggle live in AppState; apply
    // them to the service so a session started elsewhere honours them
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final appState = context.read<AppState>();
      final auto = appState.speechCaptureDevice == SpeechService.autoDeviceId;
      _service
        ..selectedDeviceId = auto
            ? null
            : appState.speechCaptureDevice.isEmpty
            ? null
            : appState.speechCaptureDevice
        // the picker only runs while the automatic source is selected
        ..setAutoCapture(auto)
        // the viewer and the console are separate switches; the toggle
        // below turns both on so the log is visible wherever you look
        ..debugLogging = appState.speechDebugLogging
        ..consoleLogging = appState.speechDebugLogging;
      _service.addListener(_onServiceChanged);
      _transcriptScroll.addListener(_onTranscriptScroll);
      _refreshDevices();
      _service.refreshAppStreams();
      // a previous session may have left an application's audio
      // stranded in the capture sink (crash, force-kill)
      _service.recoverStaleCapture();
      // Devices come and go while the app is in the background (a
      // headset plugged into the machine, a Bluetooth mic reconnecting),
      // and the automatic pick is resolved once at startup. Re-evaluate
      // when the window comes back so it is not stuck on a source that
      // disappeared.
      WidgetsBinding.instance.addObserver(this);
    });
  }

  /// Re-evaluate the automatic pick when the window regains focus.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _didChangeLifecycle(state);
  }

  void _didChangeLifecycle(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(_service.reevaluateDevices());
  }

  /// Rebuild when the service changes (device list, log entries).
  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  /// Re-enumerate the capture sources.
  Future<void> _refreshDevices() async {
    await _service.refreshCaptureDevices();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.removeListener(_onServiceChanged);
    // the picker's probe timer must not outlive the screen
    _service.setAutoCapture(false);
    _apiUrlCtrl.dispose();
    _langSearchCtrl.dispose();
    _apiKeyCtrl.dispose();
    _focusNode.dispose();
    _transcriptScroll.removeListener(_onTranscriptScroll);
    _transcriptScroll.dispose();
    _filterCtrl.dispose();
    _autoSaveTimer?.cancel();
    // dispose cannot await, but starting the flush here captures the
    // final content snapshot synchronously and lets the file write
    // finish after the route has gone away.
    unawaited(_flushAutoSave());
    _invalidateCardGeneration();
    _meterTimer?.cancel();
    if (_service.isRecording) {
      _service.stopLive(
        engine: _engine ?? SpeechEngine.whisper,
        modelPath: _modelPath ?? '',
        language: 'auto',
        onSegment: (_) {},
      );
    }
    super.dispose();
  }

  // ----------------------------------------------------------
  // live mic sensitivity meter (mimiuchi-style)
  // ----------------------------------------------------------

  Future<void> _toggleMeter() async {
    if (_meterActive) {
      await _stopMeter();
      return;
    }
    final ok = await _service.startMeter((level, device) {
      if (!mounted) return;
      setState(() {
        _meterLevel = level;
        if (device.isNotEmpty) _activeDevice = device;
      });
    });
    if (!mounted) return;
    if (ok) {
      setState(() {
        _meterActive = true;
        _error = null;
      });
    } else {
      // Name the source that failed, and say that it can be changed:
      // a bare "no microphone" reads as a dead end and the user has to
      // restart the screen to recover.
      setState(() {
        _meterActive = false;
        _error =
            'The selected capture source could not be opened '
            '(${_service.activeSource.label}). '
            'Pick another source from the capture menu to try again.';
      });
    }
  }

  Future<void> _stopMeter() async {
    await _service.stopMeter();
    if (mounted) {
      setState(() {
        _meterActive = false;
        _meterLevel = 0;
        _activeDevice = '';
      });
    }
  }

  // ----------------------------------------------------------
  // pinnable language helpers
  // ----------------------------------------------------------

  bool _isPinned(String code) =>
      context.read<AppState>().pinnedSpeechLanguages.contains(code);

  // ----------------------------------------------------------
  // hotkeys (mimiuchi keymap)
  // ----------------------------------------------------------

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // A focused text field owns the keys: typing "-", "=", Enter or a
    // letter in a text box must edit text, not trigger an action. The
    // transcript's own keys still work because it holds no text field.
    final editing =
        FocusManager.instance.primaryFocus?.context?.widget is EditableText ||
        (node.hasFocus && _isEditableFocused(node));
    final ctrl = HardwareKeyboard.instance.isControlPressed;

    // Enter toggles transcription, but not while the user types: the
    // language picker and the session-name field both use Enter.
    if (event.logicalKey == LogicalKeyboardKey.enter && !ctrl && !editing) {
      if (_immersiveMounted) return KeyEventResult.ignored;
      _toggleRecord();
      return KeyEventResult.handled;
    }

    // Escape leaves the fullscreen transcript; it is the popup/close
    // key everywhere else, so it stays outside the ctrl group.
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (!_immersiveMounted) return KeyEventResult.ignored;
      // ignore: invalid_use_of_visible_for_testing_member
      SystemNavigator.pop();
      return KeyEventResult.handled;
    }

    // Ctrl+A selects the whole transcript, Ctrl+S saves the session.
    // Both are handled before the F11 branch so they also fire while a
    // text field (session name, filter) has focus.
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyA) {
      _copyAll();
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyS) {
      if (!_segments.isEmpty) unawaited(_saveSession());
      return KeyEventResult.handled;
    }

    // F11 toggles fullscreen.
    if (event.logicalKey == LogicalKeyboardKey.f11 && !editing) {
      _toggleImmersive();
      return KeyEventResult.handled;
    }

    // Text scale is a view control, so it works even over a text field.
    if (event.logicalKey == LogicalKeyboardKey.minus ||
        event.logicalKey == LogicalKeyboardKey.equal) {
      final appState = context.read<AppState>();
      final step = event.logicalKey == LogicalKeyboardKey.minus ? -1 : 1;
      _nudgeTextScale(appState, step);
      return KeyEventResult.handled;
    }

    if (!ctrl || editing) return KeyEventResult.ignored;

    final langKeys = {
      LogicalKeyboardKey.keyA: 'ja',
      LogicalKeyboardKey.keyS: 'en',
      LogicalKeyboardKey.keyD: 'id',
      LogicalKeyboardKey.keyF: 'zh',
      LogicalKeyboardKey.keyG: 'ko',
      LogicalKeyboardKey.keyH: 'pt',
      LogicalKeyboardKey.keyJ: 'es',
      LogicalKeyboardKey.keyK: 'fr',
      LogicalKeyboardKey.keyL: 'it',
    };
    if (langKeys.containsKey(event.logicalKey)) {
      final code = langKeys[event.logicalKey]!;
      context.read<AppState>().setSpeechLanguage(code);
      return KeyEventResult.handled;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyC:
        _copyAll();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyX:
        _clearForNewSession();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyT:
        final appState = context.read<AppState>();
        appState.setSpeechAutoTranslate(!appState.speechAutoTranslate);
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Searchable + pinnable language picker sheet (mimiuchi-style).
  void _showLanguagePicker() {
    final appState = context.read<AppState>();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final pinned = appState.pinnedSpeechLanguages
              .where(_languages.containsKey)
              .map((c) => MapEntry(c, _languages[c]!))
              .toList();
          final search = _languageSearch.toLowerCase();
          final filtered = _languages.entries
              .where(
                (e) =>
                    !pinned.any((p) => p.key == e.key) &&
                    '${e.value} ${e.key}'.toLowerCase().contains(search),
              )
              .toList();

          Widget langTile(MapEntry<String, String> entry) {
            final selected = appState.speechLanguage == entry.key;
            final isPinned = pinned.any((p) => p.key == entry.key);
            return Card(
              color: selected
                  ? Theme.of(ctx).colorScheme.primaryContainer
                  : Theme.of(ctx).colorScheme.surface,
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                onTap: () {
                  appState.setSpeechLanguage(entry.key);
                  Navigator.pop(ctx);
                },
                title: Row(
                  children: [
                    Expanded(child: Text(entry.value)),
                    IconButton(
                      icon: Icon(
                        isPinned ? Icons.star : Icons.star_outline,
                        size: 18,
                        color: isPinned ? Colors.amber : null,
                      ),
                      onPressed: () {
                        appState.togglePinnedSpeechLanguage(entry.key);
                        setSheet(() {});
                      },
                    ),
                  ],
                ),
              ),
            );
          }

          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  contextMenuBuilder: AppContextMenu.editable,
                  controller: _langSearchCtrl,
                  onChanged: (v) => setSheet(() => _languageSearch = v),
                  decoration: const InputDecoration(
                    hintText: 'Search language',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                if (pinned.isNotEmpty) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Pinned',
                      style: TextStyle(
                        fontSize: fs(context, 11),
                        color: Theme.of(ctx).colorScheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [for (final e in pinned) langTile(e)],
                    ),
                  ),
                  const Divider(),
                ],
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [for (final e in filtered) langTile(e)],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _resolveEngine() async {
    final appState = context.read<AppState>();
    final preferred = appState.speechEngine == 'parakeet'
        ? SpeechEngine.parakeet
        : SpeechEngine.whisper;
    // Probing the engine and the model dir can throw (missing path
    // provider plugin, no network, unreadable cache). An uncaught
    // exception here leaves the screen blank with no explanation.
    SpeechEngine? engine;
    try {
      engine = await _service.detectEngine(preferred);
    } catch (e) {
      if (mounted) setState(() => _error = 'engine lookup failed');
      return;
    }
    if (!mounted) return;
    setState(() => _engine = engine);
    if (engine == null) return;

    // model download happens lazily on first use; pre-warm so the
    // record button is instant when engine + network allow
    try {
      _modelPath = await _service.ensureModel(
        engine,
        modelSize: appState.speechModelSize,
      );
    } catch (e) {
      _modelPath = null;
      if (mounted) setState(() => _error = 'model lookup failed');
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleRecord() async {
    final appState = context.read<AppState>();
    try {
      await _toggleRecordInner(appState);
    } catch (e) {
      // The record button must never be inert: any escaping exception
      // becomes a visible error instead of a no-op.
      if (mounted) setState(() => _error = 'recording failed');
    }
  }

  /// Request the microphone permission on Android/iOS. Returns false
  /// when it is denied, so the caller can stop instead of recording
  /// silence. Desktop has no runtime permission step.
  Future<bool> _ensureMicrophonePermission() async {
    if (kIsWeb) return true;
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    try {
      final status = await Permission.microphone.status;
      if (status.isGranted || status.isLimited) return true;
      final requested = await Permission.microphone.request();
      if (requested.isGranted || requested.isLimited) return true;
      if (!mounted) return false;
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.speechMicPermissionDenied)));
      return false;
    } catch (e) {
      debugPrint('microphone permission check failed: $e');
      return true; // let the platform report its own failure
    }
  }

  Future<void> _toggleRecordInner(AppState appState) async {
    // Android refuses the microphone without the runtime permission,
    // and the app never asked: the screen then reports "no audio" while
    // the record button spins. Ask once, before anything starts.
    if (!await _ensureMicrophonePermission()) return;
    final auto = appState.speechCaptureDevice == SpeechService.autoDeviceId;
    var engine = _engine;
    var model = _modelPath;
    if (engine == null || (model == null && appState.sttType != 'api')) {
      // prepare on demand: resolve the engine, download the model, then
      // start recording in the same tap (mimiuchi one-press behavior)
      await _prepareEngine(appState);
      engine = _engine;
      model = _modelPath;
      if (engine == null) return; // local engine truly unavailable
    }
    final language = appState.speechLanguage;

    if (_service.isRecording) {
      setState(() => _transcribing = true);
      await _service.stopLive(
        engine: engine,
        modelPath: model ?? '',
        language: language,
        onSegment: (seg) =>
            _onSegment(seg, translate: appState.speechAutoTranslate),
        apiUrl: appState.sttApiUrl,
        apiKey: appState.sttApiKey,
        onError: (msg) {
          if (!mounted) return;
          setState(() => _error = msg);
        },
      );
      // routed sources must be restored when the session ends
      if (_service.capturedAppIndex != null) {
        await _service.stopAppCapture();
        // the automatic picker owns the selection: leave it on auto so
        // the next session picks again
        if (!auto) {
          appState.setSpeechCaptureDevice('');
          _service.selectedDeviceId = null;
        }
      } else if (_service.isCombinedCapture) {
        await _service.stopCombinedCapture();
        appState.setSpeechCaptureDevice('');
        _service.selectedDeviceId = null;
      }
      if (mounted) setState(() => _transcribing = false);
      return;
    }

    // Refuse up front when the machine has no capture device at all.
    // `record` on Linux always claims permission, so without this the
    // recorder starts, captures nothing, and the screen stays empty.
    // A monitor source is a valid capture source too, so this check
    // only applies to the default (microphone) path.
    final mic = await _service.micAvailable();
    final source = _service.activeSource;
    final known = await _service.sourceAvailable(source);
    // A monitor or an application stream is a valid capture target, so a
    // missing microphone only blocks the microphone path. `sourceAvailable`
    // answers for the source actually in use, which `micAvailable` cannot:
    // it asks about any input, and `record`'s Linux device list drops
    // monitors, so choosing a monitor used to be refused as "no mic".
    if (mic == false &&
        known != true &&
        source.kind == AudioSourceKind.microphone &&
        mounted) {
      setState(
        () => _error =
            'The selected capture source could not be opened '
            '(${source.label}). Pick another source from the capture menu.',
      );
      return;
    }

    // The automatic picker resolves the source at the last moment:
    // whatever was playing is what gets recorded, and the microphone is
    // the fallback when nothing is.
    var deviceId = appState.speechCaptureDevice.isEmpty
        ? null
        : appState.speechCaptureDevice;
    if (auto) {
      final resolved = await _service.resolveAutoSource();
      deviceId = resolved.deviceId.isEmpty ? null : resolved.deviceId;
      // Only a definite false on a microphone source blocks: monitors
      // and application streams capture output, not a mic.
      if (resolved.kind == AudioSourceKind.microphone &&
          (await _service.sourceAvailable(resolved)) == false) {
        if (mounted) {
          setState(
            () => _error =
                'The automatic pick could not be opened '
                '(${resolved.label}). Pick another source from the capture menu.',
          );
        }
        return;
      }
    }

    final ok = await _service.startLive(
      engine: engine,
      modelPath: model ?? '',
      language: language,
      onSegment: (seg) =>
          _onSegment(seg, translate: appState.speechAutoTranslate),
      apiUrl: appState.sttApiUrl,
      apiKey: appState.sttApiKey,
      onError: (msg) {
        if (!mounted) return;
        setState(() => _error = msg);
      },
      deviceId: deviceId,
      // while recording, re-resolve at every chunk boundary: a new
      // application takes over, silence falls back to the microphone
      resolveNextSource: auto ? () => _service.resolveAutoSource() : null,
    );
    if (ok) _liveWallStartMs = DateTime.now().millisecondsSinceEpoch;
    if (!ok && mounted && _error == null) {
      setState(() => _error = 'capture source unavailable');
    }
    if (mounted) setState(() {});
  }

  Future<void> _prepareEngine(AppState appState) async {
    setState(() => _modelLoading = true);
    try {
      final preferred = appState.speechEngine == 'parakeet'
          ? SpeechEngine.parakeet
          : SpeechEngine.whisper;
      // Any failure here (no binary, no model dir, no network) must
      // land in the error line; otherwise the button looks inert.
      SpeechEngine? engine;
      String? model;
      try {
        engine = await _service.detectEngine(preferred);
        if (engine != null) {
          model = await _service.ensureModel(
            engine,
            modelSize: appState.speechModelSize,
          );
        }
      } catch (e) {
        if (mounted) setState(() => _error = 'engine setup failed');
        return;
      }
      if (engine == null) {
        if (mounted) setState(() => _error = 'no engine');
        return;
      }
      if (model == null) {
        if (mounted) setState(() => _error = 'model download failed');
        return;
      }
      if (mounted) {
        setState(() {
          _engine = engine;
          _modelPath = model;
          _error = null;
        });
      }
    } finally {
      if (mounted) setState(() => _modelLoading = false);
    }
  }

  /// Normalized form for duplicate detection: lowercase, punctuation
  /// and common whisper filler tokens stripped, whitespace collapsed.
  static String _dedupKey(String text) {
    var t = text.toLowerCase();
    t = t.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '');
    t = t.replaceAll(
      RegExp(r'\b(thank you|thanks|bye)\b', caseSensitive: false),
      '',
    );
    return t.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// True when [seg] repeats the previous transcript segment (exact or
  /// near-normalized) or repeats itself internally — the signature of
  /// whisper hallucinating over a chunk boundary or a silent/music-only
  /// chunk. Live STT fires chunks every 5s; music playback produces a
  /// looped "transcription" of nothing, over and over.
  bool _isDuplicateSegment(SpeechSegment seg) {
    final key = _dedupKey(seg.text);
    if (key.isEmpty) return true; // filler-only segment
    if (_segments.isEmpty) return false;
    final prevKey = _dedupKey(_segments.last.text);
    if (key == prevKey) return true;
    // near-duplicate: >70% token overlap with the previous segment and
    // at least 3 tokens (guards against re-ordered whisper outputs)
    final a = key.split(' ').toSet();
    final b = prevKey.split(' ').toSet();
    if (a.length >= 3 && b.length >= 3) {
      final overlap = a.intersection(b).length / a.union(b).length;
      if (overlap > 0.7) return true;
    }
    return false;
  }

  Future<void> _onSegment(SpeechSegment seg, {required bool translate}) async {
    if (!mounted) return;
    // 3. dedupe: whisper over music/silence repeats the same line
    // within and across chunks; drop the repeats instead of spamming
    // the transcript (and history/TTS) with them.
    if (_isDuplicateSegment(seg)) {
      setState(() {});
      return;
    }
    // follow only while the reader is at the bottom: scrolling up to
    // re-read must not yank the view back down
    final shouldFollow = _atTranscriptBottom;
    setState(() => _segments.add(seg));
    if (shouldFollow) _scrollTranscriptToEnd(animated: true);
    _contentChanged();
    HistoryService.instance.record(
      HistoryCategory.speech,
      seg.text.length > 80 ? seg.text.substring(0, 80) : seg.text,
      subtitle: seg.text,
    );

    final appState = context.read<AppState>();

    // TTS readback of the finalized segment (mimiuchi tts.enabled)
    if (appState.speechTtsReadback && seg.text.trim().isNotEmpty) {
      _audio.play(seg.text, seg.language ?? appState.speechLanguage);
    }

    // auto word cards (analyze-screen style)
    if (appState.speechAutoCards) {
      unawaited(
        _generateCards(seg.text, seg.language ?? appState.speechLanguage),
      );
    }

    // fade out old rows once new ones arrive (mimiuchi text.enable_fade)
    if (appState.speechFadeOut && _segments.length > 1) {
      final prevIdx = _segments.length - 2;
      _fadeTimers[prevIdx]?.cancel();
      _fadeTimers[prevIdx] = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _fadedSegments.add(prevIdx));
      });
    }

    if (translate) {
      try {
        final result = await _translate(
          seg.text,
          detectedLanguage: seg.language,
        );
        if (!mounted) return;
        final i = _segments.indexOf(seg);
        if (i != -1) {
          setState(() => _segments[i] = seg.copyWith(translation: result));
          _contentChanged();
        }
      } catch (_) {
        // translation is best-effort
      }
    }
  }

  Future<String> _translate(String text, {String? detectedLanguage}) async {
    final appState = context.read<AppState>();
    // Honour the translation settings instead of building a bare
    // service: use_local_translation plus the provider selector decide
    // between on-device ML Kit and a network translation, and a
    // hardcoded default ignored both.
    final service = TranslationService(
      localService: _localTranslation ??= LocalTranslationService(),
      provider: appState.useLocalTranslation
          ? TranslationProvider.mlKit
          : appState.translationProvider,
    );
    final detected = detectedLanguage?.trim();
    final request = TranslationRequest(
      sourceText: text,
      // ML Kit has no "auto" translator. Prefer the language reported
      // by STT, then an explicitly selected recording language.
      sourceLanguage:
          detected != null && detected.isNotEmpty && detected != 'auto'
          ? detected
          : appState.speechLanguage,
      targetLanguage: appState.language.isEmpty ? 'en' : appState.language,
    );
    final override = widget.translationHandler;
    if (override != null) return override(request);
    final result = await service.translate(request);
    return result.fullTranslation;
  }

  /// Lazily created on-device translator, reused across segments: ML Kit
  /// downloads a model per language pair on first use.
  LocalTranslationService? _localTranslation;

  Future<void> _transcribeFile() async {
    final appState = context.read<AppState>();
    final file = await FilePickerService.pickFile(
      // ignore: use_build_context_synchronously
      context,
      title: 'Transcribe an audio file',
      extensions: const ['wav', 'mp3', 'flac', 'ogg', 'm4a'],
      rememberKey: 'speech-audio',
    );
    if (file == null) return;

    var engine = _engine;
    var model = _modelPath;
    if (engine == null || model == null) {
      await _prepareEngine(appState);
      engine = _engine;
      model = _modelPath;
      if (engine == null || model == null) return;
    }

    setState(() {
      _transcribing = true;
      _error = null;
    });
    try {
      final language = appState.speechLanguage;
      final (text, lang) = await _service.transcribeFile(
        file,
        engine: engine,
        modelPath: model,
        language: language,
      );
      if (!mounted) return;
      await _onSegment(
        SpeechSegment(
          text: text,
          language: lang,
          startMs: 0,
          endMs: DateTime.now().millisecondsSinceEpoch,
        ),
        translate: appState.speechAutoTranslate,
      );
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  /// Segments that pass the user's character-group/regex filter. An
  /// invalid regex disables the filter instead of hiding everything.
  List<SpeechSegment> get _visibleSegments {
    if (!mounted) return _segments;
    final filter = context.read<AppState>().speechTextFilterRegExp;
    if (filter == null) return _segments;
    return [
      for (final s in _segments)
        if (filter.hasMatch(s.text)) s,
    ];
  }

  Future<void> _copyAll() async {
    final text = _visibleSegments.map((s) => s.text).join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.speechCopyAll)),
      );
    }
  }

  /// Transcript font-size chooser (0.8x..3x).
  Future<void> _showTextScaleDialog(AppState appState) async {
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Transcript text size'),
        content: StatefulBuilder(
          builder: (ctx, setDialog) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Slider(
                value: appState.speechTextScale,
                min: 0.8,
                max: 3.0,
                divisions: 22,
                label: '${appState.speechTextScale.toStringAsFixed(1)}x',
                onChanged: (v) {
                  setDialog(() => appState.setSpeechTextScale(v));
                },
              ),
              Text(
                '${appState.speechTextScale.toStringAsFixed(1)}x',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// The capture-source picker.
  ///
  /// The first entry is the system default (the microphone PulseAudio
  /// picks). The rest are the enumerated sources; a monitor source
  /// captures what another application plays on that output device.
  Widget _buildDeviceMenu(AppState appState) {
    final devices = _service.captureDevices;
    final apps = _service.appStreams;
    final selected = appState.speechCaptureDevice;
    return PopupMenuButton<String>(
      icon: const Icon(Icons.mic_none, size: 18),
      tooltip: 'Capture source',
      // the default 256px menu truncates device names badly; a wider
      // menu keeps them readable
      constraints: const BoxConstraints(minWidth: 320, maxWidth: 480),
      // the set of playing applications changes constantly
      onOpened: () => _service.refreshAppStreams(),
      onSelected: (value) {
        if (value == '__devices') {
          _showAudioDevicesSheet(appState);
          return;
        }
        if (value == SpeechService.autoDeviceId) {
          appState.setSpeechCaptureDevice(SpeechService.autoDeviceId);
          // the picker decides the device, so nothing specific is
          // selected; recording resolves it when it starts
          _service.selectedDeviceId = null;
          // arm it now: the screen may have opened on an explicit
          // device, in which case nothing else starts the probes
          _service.setAutoCapture(true);
          return;
        }
        if (value == 'combined:') {
          _startCombinedCapture(appState);
          return;
        }
        if (value.startsWith('app:')) {
          // capturing an application means routing its stream into a
          // dedicated sink and recording that sink's monitor
          final index = int.tryParse(value.substring(4));
          if (index == null) return;
          _startAppCapture(index, appState);
          return;
        }
        // an explicit source replaces the picker: stop probing so the
        // picker's label is not what the menu shows next
        appState.setSpeechCaptureDevice(value);
        _service.selectedDeviceId = value.isEmpty ? null : value;
        _service.setAutoCapture(false);
      },
      itemBuilder: (ctx) => [
        PopupMenuItem(
          value: '',
          child: Row(
            children: [
              const Icon(Icons.mic, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'System default (microphone)',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem(
          value: SpeechService.autoDeviceId,
          child: Row(
            children: [
              const Icon(Icons.auto_awesome, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Auto: pick what is playing',
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      selected == SpeechService.autoDeviceId
                          ? 'now: ${_service.autoPickLabel}'
                          : 'app audio when playing, else microphone',
                      style: TextStyle(
                        fontSize: 10,
                        color: Theme.of(ctx).hintColor,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (selected == SpeechService.autoDeviceId)
                const Icon(Icons.check, size: 14),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: AudioCaptureSource.defaultSystemOutput.deviceId,
          child: Row(
            children: [
              const Icon(Icons.speaker, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  AudioCaptureSource.defaultSystemOutput.label,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (selected == AudioCaptureSource.defaultSystemOutput.deviceId)
                const Icon(Icons.check, size: 14),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'combined:',
          child: Row(
            children: [
              const Icon(Icons.audiotrack, size: 16),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Microphone + system audio',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_service.isCombinedCapture) const Icon(Icons.check, size: 14),
            ],
          ),
        ),
        const PopupMenuDivider(),
        if (devices.isEmpty)
          const PopupMenuItem(
            enabled: false,
            child: Text('No capture sources found'),
          )
        else
          for (final d in devices)
            PopupMenuItem(
              value: d.id,
              child: Row(
                children: [
                  Icon(
                    d.isMonitor ? Icons.speaker : Icons.mic,
                    size: 16,
                    color: d.isMonitor
                        ? Theme.of(ctx).colorScheme.primary
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      d.isMonitor ? '${d.label} (app audio)' : d.label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (selected == d.id) const Icon(Icons.check, size: 14),
                ],
              ),
            ),
        if (apps.isNotEmpty) ...[
          const PopupMenuDivider(),
          for (final a in apps)
            PopupMenuItem(
              value: 'app:${a.index}',
              child: Row(
                children: [
                  const Icon(Icons.apps, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(a.name, overflow: TextOverflow.ellipsis),
                  ),
                  const Text('app', style: TextStyle(fontSize: 10)),
                ],
              ),
            ),
        ],
        const PopupMenuDivider(),
        PopupMenuItem(
          value: '__devices',
          child: Row(
            children: [
              const Icon(Icons.speaker_group, size: 16),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Audio devices & sinks',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The device and sink panel: live volumes, per-application routing and
  /// sink creation, which the capture menu has no room for.
  void _showAudioDevicesSheet(AppState appState) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const AudioDevicesSheet(),
    );
  }

  /// Capture one application's audio.
  ///
  /// The application's stream is moved into a dedicated capture sink and
  /// its monitor becomes the recording source; the stream is moved back
  /// when recording stops.
  Future<void> _startAppCapture(int index, AppState appState) async {
    setState(() => _modelLoading = true);
    final monitor = await _service.startAppCapture(index);
    if (!mounted) return;
    if (monitor == null) {
      setState(() {
        _modelLoading = false;
        // the service knows whether the sink, the stream index or the
        // move failed; reporting a generic message hides all three
        _error = _service.lastCaptureError == null
            ? 'could not capture the application'
            : 'could not capture the application: '
                  '${_service.lastCaptureError}';
      });
      return;
    }
    // record from the capture sink's monitor
    appState.setSpeechCaptureDevice(monitor);
    _service.selectedDeviceId = monitor;
    setState(() => _modelLoading = false);
    await _toggleRecordInner(appState);
  }

  /// Capture the microphone together with everything currently playing.
  Future<void> _startCombinedCapture(AppState appState) async {
    if (_service.isCombinedCapture) {
      await _service.stopCombinedCapture();
      appState.setSpeechCaptureDevice('');
      _service.selectedDeviceId = null;
      return;
    }
    setState(() => _modelLoading = true);
    final monitor = await _service.startCombinedCapture(
      microphoneId: appState.speechCaptureDevice.isEmpty
          ? null
          : appState.speechCaptureDevice,
    );
    if (!mounted) return;
    setState(() => _modelLoading = false);
    if (monitor == null) {
      setState(() => _error = 'could not capture microphone and system audio');
      return;
    }
    // The previously selected source (if any) becomes the loopback input;
    // the mixed monitor is what the recorder reads.
    appState.setSpeechCaptureDevice(monitor);
    _service.selectedDeviceId = monitor;
    await _toggleRecordInner(appState);
  }

  /// The debug log viewer: the capture + transcription pipeline, one
  /// line per event, with the command lines and their stderr.
  Future<void> _showDebugLog() async {
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Speech debug log'),
        content: SizedBox(
          width: 700,
          height: 420,
          child: ListView.builder(
            itemCount: _service.logEntries.length,
            itemBuilder: (ctx, i) {
              final e = _service.logEntries[i];
              final color = switch (e.level) {
                'error' => Theme.of(ctx).colorScheme.error,
                'warn' => Colors.orange.shade700,
                _ => null,
              };
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: SelectableText(
                  '${e.time.hour.toString().padLeft(2, '0')}:'
                  '${e.time.minute.toString().padLeft(2, '0')}:'
                  '${e.time.second.toString().padLeft(2, '0')} '
                  '[${e.level}] ${e.message}',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: color,
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _service.clearLog();
              Navigator.of(dialogCtx).pop();
            },
            child: const Text('Clear & close'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Transcript-only fullscreen view: every drop of vertical space goes
  /// to the text, at the user's chosen scale. Closes via the toolbar X
  /// or the system back gesture.
  ///
  /// Fullscreen is a route on the shell's navigator, so it covers the
  /// whole window — including a split pane that was showing the same
  /// screen, or a different one. The route therefore carries a flag for
  /// "a split was active", and on restore the shell re-opens the pane,
  /// so entering fullscreen never silently drops the user's layout.
  Future<void> _openImmersiveTranscript() async {
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      // Named so the popup dictionary scopes to the screen it covers
      // instead of whatever the shell's primary destination happens to
      // be — this route is on top, not the tab underneath it.
      settings: const RouteSettings(name: 'speech-fullscreen'),
      builder: (_) => _ImmersiveTranscriptScreen(
        segments: _segments,
        service: _service,
        liveWallStartMs: _liveWallStartMs,
        onSave: () => _saveSession(),
        // The pane that was open, redrawn beside the transcript.
        sidePane: MainNavigationShell.activeSplitPane,
      ),
    );
    _immersiveRoutes++;
    try {
      await Navigator.of(context).push(route);
    } finally {
      _immersiveRoutes--;
    }
  }

  /// F11 / the toolbar button: open the transcript fullscreen. A second
  /// press while it is already open is the system back gesture's job.
  void _toggleImmersive() {
    if (_immersiveMounted) return;
    unawaited(_openImmersiveTranscript());
  }

  /// The expand button opens this screen in the split pane so the user
  /// keeps the app shell around it, instead of a route only this tab
  /// knows about.
  void _expandToSplit() {
    MainNavigationShell.openSplitForScreen('speech');
  }

  /// Open WhisperSubs on top of this screen.
  ///
  /// It hands a video back to the video tab through AppState, so it
  /// needs the app's navigator, not a nested one.
  void _openWhisperSubs() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const WhisperSubsTab()));
  }

  /// True while the transcript-only fullscreen route is on top.
  ///
  /// Set from [didChangeDependencies]-free callbacks around the route
  /// push, so a global key press can tell whether it is talking to the
  /// inline screen or the fullscreen one.
  bool get _immersiveMounted => _immersiveRoutes > 0;
  int _immersiveRoutes = 0;

  /// Whether the node's focused child is a text field.
  bool _isEditableFocused(FocusNode node) {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    return focus.context?.widget is EditableText;
  }

  /// Step the transcript scale by [step] tenths.
  void _nudgeTextScale(AppState appState, int step) {
    final next = (appState.speechTextScale + step * 0.1).clamp(0.8, 3.0);
    appState.setSpeechTextScale(next);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final appState = context.watch<AppState>();
    final theme = Theme.of(context);
    final recording = _service.isRecording;

    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (_handleKey(_focusNode, event) == KeyEventResult.handled) {
          return;
        }
      },
      child: Column(
        children: [
          // transcript first: the text the user is here to read. The
          // controls sit under it, so they never push the newest
          // segment off the bottom of a short window.
          _transcriptPanel(theme, l10n, appState),
          // controls row
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                // record button
                FilledButton.icon(
                  onPressed: _modelLoading ? null : _toggleRecord,
                  style: FilledButton.styleFrom(
                    backgroundColor: recording
                        ? Colors.green
                        : theme.colorScheme.error.withValues(alpha: 0.85),
                    foregroundColor: Colors.white,
                  ),
                  icon: _modelLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(recording ? Icons.mic : Icons.mic_off, size: 18),
                  label: Text(
                    recording ? l10n.speechStop : l10n.speechRecord,
                    style: TextStyle(fontSize: fs(context, 13)),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _transcribing ? null : _transcribeFile,
                  icon: const Icon(Icons.audio_file, size: 18),
                  label: Text(
                    l10n.speechPickFile,
                    style: TextStyle(fontSize: fs(context, 12)),
                  ),
                ),
                const Spacer(),
                // trailing controls: a Wrap, not a plain Row-in-Row.
                // On narrow surfaces the button group is wider than the
                // space the primary record/file buttons leave behind,
                // and the overflow stripe replaced the rightmost
                // icons. Flexible + Wrap drops the icons onto a second
                // line instead of clipping them.
                Flexible(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 4,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // capture device picker: "System default" is
                      // whatever PulseAudio picks (usually the
                      // microphone); the list also holds sink monitors,
                      // which capture another application's playback.
                      _buildDeviceMenu(appState),
                      IconButton(
                        icon: Icon(
                          appState.speechShowTimestamps
                              ? Icons.schedule
                              : Icons.schedule_outlined,
                          size: 18,
                        ),
                        tooltip: appState.speechShowTimestamps
                            ? 'Hide timestamps (elapsed + uptime)'
                            : 'Show timestamps (elapsed + uptime)',
                        onPressed: () => appState.setSpeechShowTimestamps(
                          !appState.speechShowTimestamps,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.format_size, size: 18),
                        tooltip: 'Transcript text size',
                        onPressed: () => _showTextScaleDialog(appState),
                      ),
                      IconButton(
                        key: const Key('speechExpandButton'),
                        icon: const Icon(Icons.open_in_full, size: 18),
                        tooltip: 'Expand into the split pane',
                        onPressed: _expandToSplit,
                      ),
                      IconButton(
                        icon: const Icon(Icons.fullscreen, size: 18),
                        tooltip: 'Fullscreen transcript',
                        onPressed: _openImmersiveTranscript,
                      ),
                      // WhisperSubs: it was a reader tab, next to the
                      // document and browser tabs, which is where it did
                      // not belong. It is a speech tool — it transcribes
                      // another program's audio — so it sits with the
                      // rest of the capture controls.
                      IconButton(
                        icon: const Icon(Icons.graphic_eq, size: 18),
                        tooltip: 'WhisperSubs',
                        onPressed: _openWhisperSubs,
                      ),
                      IconButton(
                        icon: Icon(
                          appState.speechDebugLogging
                              ? Icons.bug_report
                              : Icons.bug_report_outlined,
                          size: 18,
                        ),
                        tooltip: appState.speechDebugLogging
                            ? 'Debug log on (viewer + console)'
                            : 'Debug log off',
                        onPressed: () {
                          final next = !appState.speechDebugLogging;
                          appState.setSpeechDebugLogging(next);
                          _service
                            ..debugLogging = next
                            ..consoleLogging = next;
                          if (next) _showDebugLog();
                        },
                      ),
                      IconButton(
                        key: const Key('speechEditToggle'),
                        icon: Icon(
                          _editing ? Icons.check : Icons.edit_outlined,
                          size: 18,
                        ),
                        tooltip: _editing
                            ? 'Finish editing the transcript'
                            : 'Edit the transcript',
                        onPressed: _segments.isEmpty
                            ? null
                            : () => setState(() => _editing = !_editing),
                      ),
                      IconButton(
                        icon: const Icon(Icons.copy, size: 18),
                        tooltip: '${l10n.speechCopyAll} (Ctrl+C)',
                        onPressed: _segments.isEmpty ? null : _copyAll,
                      ),
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.folder_open, size: 18),
                        tooltip: 'Sessions',
                        onSelected: (v) {
                          if (v == 'save') _saveSession();
                          if (v == 'backup') _backupTranscript();
                          if (v.startsWith('load:')) {
                            _loadSession(v.substring(5));
                          }
                          if (v.startsWith('delete:')) {
                            _deleteSession(v.substring(7));
                          }
                        },
                        itemBuilder: (ctx) => [
                          const PopupMenuItem(
                            value: 'save',
                            child: Text('Save session'),
                          ),
                          const PopupMenuItem(
                            value: 'backup',
                            child: Text('Backup transcript…'),
                          ),
                          const PopupMenuDivider(),
                          if (_savedSessions.isEmpty)
                            const PopupMenuItem(
                              enabled: false,
                              child: Text('No saved sessions'),
                            )
                          else
                            for (final name in _savedSessions)
                              PopupMenuItem(
                                value: 'load:$name',
                                child: Row(
                                  children: [
                                    const Icon(Icons.folder, size: 16),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            LabelService.instance
                                                    .get(
                                                      LabelService
                                                          .domainSpeechSession,
                                                      name,
                                                    )
                                                    ?.name ??
                                                name,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          ItemLabelBadges(
                                            domain: LabelService
                                                .domainSpeechSession,
                                            id: name,
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.label_outline,
                                        size: 16,
                                      ),
                                      tooltip: 'Bookmark / rename / tags',
                                      onPressed: () => showItemLabelSheet(
                                        context,
                                        LabelService.domainSpeechSession,
                                        name,
                                        defaultName: name,
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 16,
                                      ),
                                      onPressed: () => _deleteSession(name),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                      IconButton(
                        icon: const Icon(Icons.note_add, size: 18),
                        tooltip: 'New session (clears current; auto-saves)',
                        onPressed: _segments.isEmpty
                            ? null
                            : _clearForNewSession,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // status line
          if (_transcribing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: LinearProgressIndicator(),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                // the error text is read into a local first: the field
                // can be cleared by a rebuild between the guard and
                // the read, and the assertion would crash the screen
                _engine == null ? l10n.speechNoEngine : (_error ?? ''),
                style: TextStyle(
                  fontSize: fs(context, 11),
                  color: theme.colorScheme.error,
                ),
              ),
            ),

          // settings stack (mimiuchi-style)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // --- STT engine type
                // Wrap, not Row: on narrow surfaces the "Engine:" label
                // plus the two-segment SegmentedButton do not fit on one
                // line, and a Row renders the overflow stripe.
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Text(
                      '${l10n.speechEngine}:',
                      style: TextStyle(fontSize: fs(context, 12)),
                    ),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'local', label: Text('Local')),
                        ButtonSegment(value: 'api', label: Text('STT API')),
                      ],
                      selected: {appState.sttType},
                      onSelectionChanged: (sel) {
                        appState.setSttType(sel.first);
                        setState(() {
                          _engine = null;
                          _modelPath = null;
                        });
                        _resolveEngine();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // --- API fields
                if (appState.sttType == 'api') ...[
                  TextField(
                    contextMenuBuilder: AppContextMenu.editable,
                    controller: _apiUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'API URL',
                      hintText:
                          'https://api.openai.com/v1/audio/transcriptions',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: appState.setSttApiUrl,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    contextMenuBuilder: AppContextMenu.editable,
                    controller: _apiKeyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'API Key',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: appState.setSttApiKey,
                  ),
                  const SizedBox(height: 10),
                ],

                // --- whisper model (local only)
                if (appState.sttType == 'local')
                  Row(
                    children: [
                      Text(
                        '${l10n.speechModel}:',
                        style: TextStyle(fontSize: fs(context, 12)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButton<String>(
                          value: appState.speechModelSize,
                          isExpanded: true,
                          items: SpeechService.whisperModelTitles.entries
                              .map(
                                (e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Text(
                                    e.value,
                                    style: TextStyle(fontSize: fs(context, 12)),
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) {
                            if (v == null) return;
                            appState.setSpeechModelSize(v);
                            setState(() => _modelPath = null);
                            _resolveEngine();
                          },
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 10),

                // --- sensitivity meter with live mic test
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: _toggleMeter,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: _meterActive
                            ? theme.colorScheme.primaryContainer
                            : null,
                      ),
                      child: Text(
                        _meterActive ? 'Stop mic test' : 'Test mic',
                        style: TextStyle(fontSize: fs(context, 12)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: _meterLevel,
                          minHeight: 14,
                          backgroundColor: _meterLevel == 0
                              ? theme.colorScheme.surfaceContainerHighest
                              : Colors.green.withValues(alpha: 0.3),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            _meterLevel > 0.5 ? Colors.orange : Colors.green,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_activeDevice.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, left: 4),
                    child: Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 8,
                          color: _meterActive
                              ? Colors.redAccent
                              : Colors.transparent,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'device: $_activeDevice',
                            style: TextStyle(
                              fontSize: fs(context, 10),
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.6,
                              ),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),

                // --- language selector (search + pin)
                Row(
                  children: [
                    Text(
                      '${l10n.speechLanguage}:',
                      style: TextStyle(fontSize: fs(context, 12)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _showLanguagePicker(),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                        ),
                        child: Row(
                          children: [
                            if (_isPinned(appState.speechLanguage))
                              Icon(Icons.star, size: 14, color: Colors.amber)
                            else
                              const Icon(Icons.language, size: 14),
                            const SizedBox(width: 8),
                            Text(
                              appState.speechLanguage == 'auto'
                                  ? 'Auto-detect'
                                  : '${appState.speechLanguage}  ·  ${_languages[appState.speechLanguage] ?? ''}',
                              style: TextStyle(fontSize: fs(context, 12)),
                            ),
                            const Spacer(),
                            const Icon(Icons.arrow_drop_down, size: 18),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // --- auto translate + TTS readback + fade toggles
                Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.speechAutoTranslate,
                          style: TextStyle(fontSize: fs(context, 12)),
                        ),
                        Switch(
                          value: appState.speechAutoTranslate,
                          onChanged: appState.setSpeechAutoTranslate,
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'TTS readback',
                          style: TextStyle(fontSize: fs(context, 12)),
                        ),
                        Switch(
                          value: appState.speechTtsReadback,
                          onChanged: appState.setSpeechTtsReadback,
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Side-by-side',
                          style: TextStyle(fontSize: fs(context, 12)),
                        ),
                        Switch(
                          value: appState.speechSideBySide,
                          onChanged: appState.setSpeechSideBySide,
                        ),
                      ],
                    ),
                    // Furigana (Japanese) / pinyin (Chinese) ruby over
                    // the transcript, on by default.
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Ruby (furigana/pinyin)',
                          style: TextStyle(fontSize: fs(context, 12)),
                        ),
                        Switch(
                          key: const Key('speechRubySwitch'),
                          // ruby on by default: 'auto' picks furigana for
                          // Japanese and pinyin for Chinese
                          value: appState.readingStyle != 'off',
                          onChanged: (v) =>
                              appState.setReadingStyle(v ? 'auto' : 'off'),
                        ),
                      ],
                    ),
                    // Character-group / regex filter for what is shown
                    // and copied.
                    SizedBox(
                      width: 190,
                      child: TextField(
                        key: const Key('speechFilterField'),
                        controller: _filterCtrl,
                        decoration: InputDecoration(
                          isDense: true,
                          labelText: 'Filter (regex)',
                          hintText: '[\u4e00-\u9fff]',
                        ),
                        onSubmitted: (v) =>
                            appState.setSpeechTextFilter(v.trim()),
                      ),
                    ),
                    // Generate word cards for everything recognized so
                    // far. Sits beside the side-by-side switch because it
                    // feeds that layout's third panel.
                    Tooltip(
                      message: 'Generate word cards from the transcript',
                      child: OutlinedButton.icon(
                        onPressed: _cardsGenerating || _segments.isEmpty
                            ? null
                            : _generateCardsForAll,
                        icon: _cardsGenerating
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.style_outlined, size: 16),
                        label: Text(
                          _cards.isEmpty
                              ? 'Word cards'
                              : 'Add (${_cards.length})',
                          style: TextStyle(fontSize: fs(context, 12)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          const Divider(height: 1),

          // In the stacked layout the requested deck stays inline with
          // the speech controls. Side-by-side places it on the right or
          // in its own third panel instead, never in two places at once.
          if (_cards.isNotEmpty && !appState.speechSideBySide)
            Container(
              key: const Key('speechInlineCards'),
              height: 150,
              margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.3,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                    child: Row(
                      children: [
                        Icon(
                          Icons.style,
                          size: 14,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Word cards (${_cards.length})',
                          style: TextStyle(
                            fontSize: fs(context, 11),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close, size: 14),
                          tooltip: 'Clear cards',
                          onPressed: _clearCards,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: GridView.builder(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 220,
                            childAspectRatio: 2.4,
                            crossAxisSpacing: 6,
                            mainAxisSpacing: 6,
                          ),
                      itemCount: _cards.length,
                      itemBuilder: (context, index) => _SpeechCard(
                        word: _cards[index],
                        onTap: () async {
                          await Clipboard.setData(
                            ClipboardData(text: _cards[index].word),
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('copied ${_cards[index].word}'),
                                duration: const Duration(milliseconds: 700),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// The transcript list, plus the go-to-bottom button.
  ///
  /// Named so it can be placed before the controls: the text is the
  /// reason the screen is open, and the record controls are secondary.
  Widget _transcriptPanel(
    ThemeData theme,
    AppLocalizations l10n,
    AppState appState,
  ) {
    return Expanded(
      child: Stack(
        children: [
          _visibleSegments.isEmpty
              ? Center(
                  child: Text(
                    l10n.speechEmpty,
                    style: TextStyle(
                      fontSize: fs(context, 12),
                      color: theme.colorScheme.outline,
                    ),
                  ),
                )
              : appState.speechSideBySide
              ? _buildSideBySide(theme, appState)
              : _buildStacked(theme, appState),
          if (_showJumpToLatest)
            Positioned(
              right: 12,
              bottom: 12,
              child: FloatingActionButton.small(
                key: const Key('jumpToLatestButton'),
                onPressed: _jumpToLatestSegment,
                tooltip: 'Jump to the latest segment',
                child: const Icon(Icons.vertical_align_bottom),
              ),
            ),
        ],
      ),
    );
  }

  /// True when the transcription list is already at (or very near)
  /// the bottom, which is when new segments should pull the view down.
  bool get _atTranscriptBottom {
    if (!_transcriptScroll.hasClients) return true;
    final position = _transcriptScroll.position;
    return position.maxScrollExtent - position.pixels < 96;
  }

  /// Scroll the transcription to the newest segment. Runs after the
  /// frame so the freshly added row has a layout extent.
  void _scrollTranscriptToEnd({bool animated = false}) {
    if (!_transcriptScroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_transcriptScroll.hasClients) return;
      final target = _transcriptScroll.position.maxScrollExtent;
      if (animated) {
        _transcriptScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      } else {
        _transcriptScroll.jumpTo(target);
      }
    });
  }

  /// Scroll back to the newest segment on demand (the floating button).
  void _jumpToLatestSegment() {
    _followTranscript = true;
    _showJumpToLatest = false;
    _scrollTranscriptToEnd(animated: true);
  }

  /// Track whether the list is parked away from the bottom.
  void _onTranscriptScroll() {
    if (!_transcriptScroll.hasClients) return;
    final away =
        _transcriptScroll.position.maxScrollExtent -
            _transcriptScroll.position.pixels >
        96;
    if (away != _showJumpToLatest && mounted) {
      setState(() => _showJumpToLatest = away);
    }
  }

  /// Test hooks drive the real segment/session workflows without a live
  /// capture engine or external dictionary and translation services.
  @visibleForTesting
  void debugAddSegments(List<String> texts, {int? wallStartMs}) {
    if (wallStartMs != null) _liveWallStartMs = wallStartMs;
    final base = _segments.isEmpty ? 0 : _segments.last.endMs;
    final shouldFollow = _atTranscriptBottom;
    setState(() {
      for (var i = 0; i < texts.length; i++) {
        _segments.add(
          SpeechSegment(
            text: texts[i],
            language: _languageFromState(),
            startMs: base + i * 1000,
            endMs: base + (i + 1) * 1000,
          ),
        );
      }
    });
    if (texts.isNotEmpty) {
      _contentChanged();
      if (shouldFollow) _scrollTranscriptToEnd(animated: true);
    }
  }

  @visibleForTesting
  Future<void> debugAddSegment(
    SpeechSegment segment, {
    bool translate = false,
    int? wallStartMs,
  }) {
    if (wallStartMs != null) _liveWallStartMs = wallStartMs;
    return _onSegment(segment, translate: translate);
  }

  @visibleForTesting
  void debugSetCards(List<AnalyzedWord> cards) {
    _invalidateCardGeneration();
    setState(() => _cards = List.of(cards));
    _contentChanged();
  }

  @visibleForTesting
  Future<void> debugLoadSession(String name) => _loadSession(name);

  @visibleForTesting
  Future<void> debugClearForNewSession() => _clearForNewSession();

  @visibleForTesting
  Future<void> debugWaitForAutoSave() async {
    final active = _autoSaveFlush;
    if (active != null) await active;
    await _lastSessionWrite;
  }

  /// Language label for a test-injected segment.
  String _languageFromState() {
    try {
      return context.read<AppState>().speechLanguage;
    } catch (_) {
      return 'auto';
    }
  }

  /// Look a segment up in the dictionary search screen: the same
  /// handoff the analyze screen uses, so a word heard in the session
  /// opens already filled in.
  Future<void> _lookupSegment(SpeechSegment seg) async {
    final term = seg.text.trim();
    if (term.isEmpty) return;
    AnalyzerProvider.pendingSearchQuery = term;
    // open the split pane where one is available, otherwise navigate:
    // the user asked to see the entry, not to keep reading here
    MainNavigationShell.openSplitForScreen('search');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('looking up "$term"'),
        duration: const Duration(milliseconds: 900),
      ),
    );
  }

  Widget _buildStacked(
    ThemeData theme,
    AppState appState, {
    bool includeInlineCards = false,
  }) {
    final segments = _visibleSegments;
    final cardRow = includeInlineCards && _cards.isNotEmpty ? 1 : 0;
    return ListView.builder(
      controller: _transcriptScroll,
      padding: const EdgeInsets.all(12),
      itemCount: segments.length + cardRow,
      itemBuilder: (context, index) {
        if (index == segments.length) {
          return SizedBox(
            key: const Key('speechInlineCards'),
            height: 220,
            child: _buildCardsPanelContent(theme, appState),
          );
        }
        final seg = segments[index];
        final sourceIndex = _segments.indexOf(seg);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Opacity(
              opacity: _fadedSegments.contains(sourceIndex) ? 0.35 : 1.0,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (appState.speechShowTimestamps) ...[
                    Container(
                      margin: const EdgeInsets.only(top: 4, right: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _fmtClock(seg.startMs),
                        style: TextStyle(
                          fontSize: fs(context, 10),
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    // wall-clock uptime of the segment (mimiuchi log)
                    Text(
                      _uptimeAt(seg.startMs),
                      style: TextStyle(
                        fontSize: fs(context, 9),
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.45,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: _annotatedIfEnabled(
                      context,
                      seg,
                      scale: appState.speechTextScale,
                      index: sourceIndex,
                    ),
                  ),
                ],
              ),
            ),
            if (seg.translation != null)
              Padding(
                padding: const EdgeInsets.only(left: 48, top: 2),
                child: SelectableText(
                  contextMenuBuilder: AppContextMenu.editable,
                  seg.translation!,
                  style: TextStyle(
                    fontSize: fs(context, 12, 'translations'),
                    height: 1.4,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: Key('lookupSegment_$index'),
                icon: const Icon(Icons.search, size: 14),
                label: const Text('Look up'),
                onPressed: () => _lookupSegment(seg),
              ),
            ),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }

  Widget _buildOriginalColumn(AppState appState) {
    final segments = _visibleSegments;
    return ListView.builder(
      key: const Key('speechOriginalColumn'),
      controller: _transcriptScroll,
      padding: const EdgeInsets.all(12),
      itemCount: segments.length,
      itemBuilder: (context, index) {
        final segment = segments[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _annotatedIfEnabled(
            context,
            segment,
            scale: appState.speechTextScale,
            index: _segments.indexOf(segment),
          ),
        );
      },
    );
  }

  Widget _buildTranslationColumn(
    ThemeData theme,
    AppState appState, {
    bool includeCards = false,
  }) {
    final segments = _visibleSegments;
    final cardRow = includeCards && _cards.isNotEmpty ? 1 : 0;
    return ListView.builder(
      key: const Key('speechTranslationColumn'),
      padding: const EdgeInsets.all(12),
      itemCount: segments.length + cardRow,
      itemBuilder: (context, index) {
        if (index == segments.length) {
          return SizedBox(
            key: const Key('speechRightCards'),
            height: 220,
            child: _buildCardsPanelContent(theme, appState),
          );
        }
        final translation = segments[index].translation ?? '…';
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: SelectableText(
            contextMenuBuilder: AppContextMenu.editable,
            translation,
            style: TextStyle(
              fontSize:
                  fs(context, 12, 'translations') * appState.speechTextScale,
              height: 2.05,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
            ),
          ),
        );
      },
    );
  }

  void _resetColumnSplits() {
    setState(() {
      _sideBySideSplit = 0.5;
      _threeColumnLeft = 1 / 3;
      _threeColumnTranslation = 1 / 3;
    });
  }

  Widget _buildSideBySide(ThemeData theme, AppState appState) {
    if (_editing) {
      return _buildStacked(theme, appState, includeInlineCards: true);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final threeCols = constraints.maxWidth > 900;
        final twoCols = constraints.maxWidth > 600;
        if (threeCols) {
          const dividerWidth = 12.0;
          const minShare = 0.15;
          final available = constraints.maxWidth - dividerWidth;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: available * _threeColumnLeft,
                child: _buildOriginalColumn(appState),
              ),
              _SideBySideDivider(
                key: const Key('speechPrimaryDivider'),
                onDrag: (dx) {
                  final cardsShare =
                      1 - _threeColumnLeft - _threeColumnTranslation;
                  final next =
                      (_threeColumnLeft + dx / available).clamp(
                            minShare,
                            1 - cardsShare - minShare,
                          )
                          as double;
                  final delta = next - _threeColumnLeft;
                  if (delta == 0) return;
                  setState(() {
                    _threeColumnLeft = next;
                    _threeColumnTranslation -= delta;
                  });
                },
                onReset: _resetColumnSplits,
              ),
              SizedBox(
                width: available * _threeColumnTranslation,
                child: _buildTranslationColumn(theme, appState),
              ),
              _SideBySideDivider(
                key: const Key('speechCardsDivider'),
                onDrag: (dx) {
                  final next =
                      (_threeColumnTranslation + dx / available).clamp(
                            minShare,
                            1 - _threeColumnLeft - minShare,
                          )
                          as double;
                  if (next == _threeColumnTranslation) return;
                  setState(() => _threeColumnTranslation = next);
                },
                onReset: _resetColumnSplits,
              ),
              Expanded(child: _buildCardsPanel(theme, appState)),
            ],
          );
        }
        if (!twoCols) {
          return _buildStacked(theme, appState, includeInlineCards: true);
        }
        final available = constraints.maxWidth - 6;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: available * _sideBySideSplit,
              child: _buildOriginalColumn(appState),
            ),
            _SideBySideDivider(
              key: const Key('speechPrimaryDivider'),
              onDrag: (dx) {
                final next =
                    (_sideBySideSplit + dx / available).clamp(0.2, 0.8)
                        as double;
                if (next != _sideBySideSplit) {
                  setState(() => _sideBySideSplit = next);
                }
              },
              onReset: _resetColumnSplits,
            ),
            Expanded(
              child: _buildTranslationColumn(
                theme,
                appState,
                includeCards: true,
              ),
            ),
          ],
        );
      },
    );
  }

  /// Third column of the side-by-side layout: the generated word cards.
  Widget _buildCardsPanel(ThemeData theme, AppState appState) {
    return KeyedSubtree(
      key: const Key('speechThreePanelCards'),
      child: _buildCardsPanelContent(theme, appState),
    );
  }

  Widget _buildCardsPanelContent(ThemeData theme, AppState appState) {
    if (_cards.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _cardsGenerating
                ? 'Generating word cards…'
                : 'No word cards yet.\nRecognized text appears here as cards.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: fs(context, 11),
              color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            ),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(8),
      itemCount: _cards.length,
      itemBuilder: (context, index) => _SpeechCard(word: _cards[index]),
    );
  }

  // ----------------------------------------------------------
  // auto word cards (shared generator, per segment)
  // ----------------------------------------------------------

  /// Enqueue cards for one recognized segment. Speech arrives faster
  /// than dictionary lookups; dropping a request whenever one is active
  /// silently loses every later segment.
  Future<int> _generateCards(String text, String language) {
    if (text.trim().isEmpty) return Future.value(0);
    final job = _SpeechCardJob(
      text: text,
      language: language,
      epoch: _sessionEpoch,
    );
    _cardQueue.add(job);
    unawaited(_drainCardQueue());
    return job.completer.future;
  }

  Future<void> _drainCardQueue() async {
    if (_cardWorkerRunning) return;
    _cardWorkerRunning = true;
    try {
      while (_cardQueue.isNotEmpty) {
        final job = _cardQueue.removeFirst();
        if (job.epoch != _sessionEpoch || !mounted) {
          job.completer.complete(0);
          continue;
        }
        try {
          final override = context.read<AppState>().wiktionaryLanguage;
          final result = await _generator.generate(
            job.text,
            job.language,
            wiktionaryOverride: override,
          );
          if (job.epoch != _sessionEpoch || !mounted) {
            // The generator has no cancellation. Its stale result must
            // not leak into a cleared or newly loaded session.
            _generator.clear();
            job.completer.complete(0);
            continue;
          }
          final merged = mergeWordDecks(_cards, result.newCards);
          final next = merged.length > WordCardGenerator.maxDeck
              ? merged.sublist(merged.length - WordCardGenerator.maxDeck)
              : merged;
          final added = next.length - _cards.length;
          if (added != 0 || result.newCards.isNotEmpty) {
            setState(() => _cards = next);
            _contentChanged();
          }
          job.completer.complete(added < 0 ? 0 : added);
        } catch (error, stack) {
          job.completer.completeError(error, stack);
        }
      }
    } finally {
      _cardWorkerRunning = false;
      if (mounted) setState(() {});
    }
  }

  /// Invalidate queued and in-flight card work without awaiting a
  /// dictionary backend. A stale in-flight job clears its own generator
  /// result before the next queued job starts.
  void _invalidateCardGeneration() {
    _sessionEpoch++;
    while (_cardQueue.isNotEmpty) {
      _cardQueue.removeFirst().completer.complete(0);
    }
    _generator.clear();
  }

  bool get _cardsGenerating =>
      _cardWorkerRunning || _cardQueue.isNotEmpty || _generator.isGenerating;

  /// Generate cards across the whole transcript so far.
  Future<void> _generateCardsForAll() async {
    if (_cardsGenerating) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Word cards are already being generated')),
      );
      return;
    }
    final whole = _segments.map((s) => s.text).join('\n');
    if (whole.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nothing to make cards from yet')),
      );
      return;
    }
    final epoch = _sessionEpoch;
    final added = await _generateCards(
      whole,
      context.read<AppState>().speechLanguage,
    );
    if (!mounted || epoch != _sessionEpoch) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? 'Added $added word card${added == 1 ? '' : 's'}'
              : 'No new words found in the transcript',
        ),
      ),
    );
  }

  void _clearCards() {
    _invalidateCardGeneration();
    setState(() => _cards = const []);
    _contentChanged();
  }

  List<AnalyzedWord> _cards = const [];
  late final WordCardGenerator _generator =
      widget.cardGenerator ?? WordCardGenerator();
  final ListQueue<_SpeechCardJob> _cardQueue = ListQueue();
  bool _cardWorkerRunning = false;
  int _sessionEpoch = 0;

  // ----------------------------------------------------------
  // transcription sessions (mimiuchi save/export log)
  // ----------------------------------------------------------

  File get _sessionsFile =>
      widget.sessionsFile ??
      File('${Directory.systemTemp.path}/lang_speech_sessions.json');

  static const String _sessionMetaKey = 'sessionMeta';

  /// Segment rows plus one metadata row. Keeping the original list
  /// format reads existing sessions while preserving the card objects
  /// and the wall-clock origin needed for absolute timestamps.
  List<Map<String, dynamic>> _sessionRows() {
    return [
      for (final s in _segments)
        {
          'text': s.text,
          'language': s.language,
          'startMs': s.startMs,
          'endMs': s.endMs,
          if (s.translation != null) 'translation': s.translation,
        },
      {
        _sessionMetaKey: true,
        'wallStartMs': _liveWallStartMs,
        'cards': [for (final card in _cards) _cardToJson(card)],
      },
    ];
  }

  Map<String, dynamic> _cardToJson(AnalyzedWord card) => {
    'word': card.word,
    if (card.reading != null) 'reading': card.reading,
    if (card.frequency != null) 'frequency': card.frequency,
    if (card.sentence != null) 'sentence': card.sentence,
    'ichiMoeDefinitions': card.ichiMoeDefinitions,
    if (card.wiktionaryHtml != null) 'wiktionaryHtml': card.wiktionaryHtml,
    'wiktionaryDefinitions': card.wiktionaryDefinitions,
    'kanjiList': card.kanjiList,
    'kanjiDetails': card.kanjiDetails,
    'kanjipediaData': card.kanjipediaData,
    'localDefinitions': card.localDefinitions,
    if (card.mdbgData != null)
      'mdbgData': {
        'pinyin': card.mdbgData!.pinyin,
        'definitions': card.mdbgData!.definitions,
        'traditional': card.mdbgData!.traditional,
        'simplified': card.mdbgData!.simplified,
      },
    'nestedEntries': [
      for (final nested in card.nestedEntries) _cardToJson(nested),
    ],
    if (card.sourceDictionary != null)
      'sourceDictionary': card.sourceDictionary,
  };

  List<String> _jsonStrings(dynamic value) => [
    if (value is List)
      for (final item in value) item.toString(),
  ];

  List<AnalyzedWord> _cardList(dynamic value) {
    if (value is! List) return const [];
    final cards = <AnalyzedWord>[];
    for (final item in value) {
      final card = _cardFromJson(item);
      if (card != null) cards.add(card);
    }
    return cards;
  }

  AnalyzedWord? _cardFromJson(dynamic value) {
    if (value is String) return AnalyzedWord(word: value);
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final word = json['word']?.toString() ?? json['card']?.toString() ?? '';
    if (word.isEmpty) return null;
    final mdbg = json['mdbgData'];
    return AnalyzedWord(
      word: word,
      reading: json['reading']?.toString(),
      frequency: (json['frequency'] as num?)?.toInt(),
      sentence: json['sentence']?.toString(),
      ichiMoeDefinitions: _jsonStrings(json['ichiMoeDefinitions']),
      wiktionaryHtml: json['wiktionaryHtml']?.toString(),
      wiktionaryDefinitions: _jsonStrings(json['wiktionaryDefinitions']),
      kanjiList: _jsonStrings(json['kanjiList']),
      kanjiDetails: json['kanjiDetails'] is Map
          ? Map<String, dynamic>.from(json['kanjiDetails'] as Map)
          : const {},
      kanjipediaData: json['kanjipediaData'] is Map
          ? {
              for (final entry in (json['kanjipediaData'] as Map).entries)
                if (entry.value is Map)
                  entry.key.toString(): (entry.value as Map).map(
                    (key, value) => MapEntry(key.toString(), value.toString()),
                  ),
            }
          : const {},
      localDefinitions: json['localDefinitions'] is List
          ? [
              for (final item in json['localDefinitions'] as List)
                if (item is Map) Map<String, dynamic>.from(item),
            ]
          : const [],
      mdbgData: mdbg is Map
          ? MdbgData(
              pinyin: mdbg['pinyin']?.toString() ?? '',
              definitions: _jsonStrings(mdbg['definitions']),
              traditional: mdbg['traditional']?.toString(),
              simplified: mdbg['simplified']?.toString(),
            )
          : null,
      nestedEntries: _cardList(json['nestedEntries']),
      sourceDictionary: json['sourceDictionary']?.toString(),
    );
  }

  Map<String, List<Map<String, dynamic>>> _readSessions() {
    try {
      final f = _sessionsFile;
      if (!f.existsSync()) return {};
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return {};
      return decoded.map(
        (k, v) => MapEntry(
          k.toString(),
          (v as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList(),
        ),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> _lastSessionWrite = Future.value();

  Future<void> _writeSessions(
    Map<String, List<Map<String, dynamic>>> sessions,
  ) {
    final write = _writeSessionRows(sessions);
    _lastSessionWrite = write;
    return write;
  }

  Future<void> _writeSessionRows(
    Map<String, List<Map<String, dynamic>>> sessions,
  ) async {
    await _sessionsFile.writeAsString(jsonEncode(sessions), flush: true);
    if (mounted) {
      setState(() => _savedSessions = sessions.keys.toList()..sort());
    }
  }

  Future<void> _loadSessions() async {
    final sessions = _readSessions();
    await LabelService.instance.preload(LabelService.domainSpeechSession);
    if (!mounted) return;
    setState(() => _savedSessions = sessions.keys.toList()..sort());
  }

  void _contentChanged() {
    _contentVersion++;
    _scheduleAutoSave();
  }

  /// Persist shortly after the last content change. The flush is shared
  /// so a timer, manual action, and dispose never run overlapping writes.
  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    if (_segments.isEmpty || _contentVersion == _autoSavedContentVersion) {
      return;
    }
    _autoSaveTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      unawaited(_flushAutoSave());
    });
  }

  String _unusedAutoSessionName(Map<String, Object?> sessions) {
    final base = 'auto ${DateTime.now().toIso8601String().substring(0, 16)}';
    if (!sessions.containsKey(base)) return base;
    var suffix = 2;
    while (sessions.containsKey('$base ($suffix)')) {
      suffix++;
    }
    return '$base ($suffix)';
  }

  Future<void> _flushAutoSave() {
    final active = _autoSaveFlush;
    if (active != null) return active;
    if (_segments.isEmpty || _contentVersion == _autoSavedContentVersion) {
      return Future.value();
    }
    late final Future<void> flush;
    flush = _drainAutoSaves().whenComplete(() {
      if (identical(_autoSaveFlush, flush)) _autoSaveFlush = null;
    });
    _autoSaveFlush = flush;
    return flush;
  }

  Future<void> _drainAutoSaves() async {
    // Content can change while file I/O is awaiting. Drain until the
    // saved version catches up, including changes made during dispose.
    while (_segments.isNotEmpty &&
        _contentVersion != _autoSavedContentVersion) {
      final sessions = _readSessions();
      if (_autoSessionName.isEmpty) {
        _autoSessionName = _unusedAutoSessionName(sessions);
      }
      final version = _contentVersion;
      sessions[_autoSessionName] = _sessionRows();
      await _writeSessions(sessions);
      _autoSavedContentVersion = version;
    }
    // Deliberately silent: a SnackBar per completed sentence covers the
    // transcript exactly where the user is reading.
  }

  Future<void> _saveSession() async {
    if (_segments.isEmpty) return;
    final active = _autoSaveFlush;
    if (active != null) await active;
    if (!mounted) return;
    final name = _sessionName.trim().isEmpty
        ? 'session ${DateTime.now().toIso8601String().substring(0, 16)}'
        : _sessionName.trim();
    final version = _contentVersion;
    final sessions = _readSessions();
    sessions[name] = _sessionRows();
    await _writeSessions(sessions);
    if (_autoSessionName.isEmpty) _autoSessionName = name;
    if (_autoSessionName == name) {
      _autoSavedContentVersion = version;
      _autoSaveTimer?.cancel();
    }
    if (_contentVersion != _autoSavedContentVersion) _scheduleAutoSave();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('saved session "$name"')));
  }

  Future<void> _loadSession(String name) async {
    _autoSaveTimer?.cancel();
    await _flushAutoSave();
    if (!mounted) return;
    final rows = _readSessions()[name];
    if (rows == null) return;
    final metadata = rows.firstWhere(
      (row) => row[_sessionMetaKey] == true,
      orElse: () => const {},
    );
    final restored = [
      for (final r in rows)
        if (r[_sessionMetaKey] != true && r.containsKey('text'))
          SpeechSegment(
            text: r['text']?.toString() ?? '',
            language: r['language']?.toString(),
            startMs: (r['startMs'] as num?)?.toInt() ?? 0,
            endMs: (r['endMs'] as num?)?.toInt() ?? 0,
            translation: r['translation']?.toString(),
          ),
    ];
    final cards = _cardsFor(rows);
    final wallStart = (metadata['wallStartMs'] as num?)?.toInt() ?? 0;
    _invalidateCardGeneration();
    for (final timer in _fadeTimers.values) {
      timer.cancel();
    }
    _fadeTimers.clear();
    _contentVersion++;
    _autoSavedContentVersion = _contentVersion;
    _autoSessionName = name;
    setState(() {
      _segments
        ..clear()
        ..addAll(restored);
      _cards = cards;
      _liveWallStartMs = wallStart;
      _fadedSegments.clear();
      _followTranscript = true;
      _showJumpToLatest = false;
    });
    _scrollTranscriptToEnd();
  }

  /// Restore the stored objects directly; regeneration would discard
  /// definitions and require a network for what is already local data.
  List<AnalyzedWord> _cardsFor(List<Map<String, dynamic>> rows) {
    final cards = <AnalyzedWord>[];
    for (final row in rows) {
      if (row[_sessionMetaKey] == true) {
        cards.addAll(_cardList(row['cards']));
      }
      if (row.containsKey('card')) {
        final card = _cardFromJson(row['card']);
        if (card != null) cards.add(card);
      }
    }
    final known = <String>{};
    return [
      for (final card in cards)
        if (known.add(card.word)) card,
    ];
  }

  Future<void> _deleteSession(String name) async {
    final sessions = _readSessions();
    sessions.remove(name);
    await _writeSessions(sessions);
  }

  /// Export the current transcript to a user-chosen file (backup).
  Future<void> _backupTranscript() async {
    if (_segments.isEmpty) return;
    final picked = await FilePicker.platform.saveFile(
      fileName:
          'transcript_${DateTime.now().toIso8601String().substring(0, 10)}.txt',
      type: FileType.custom,
      allowedExtensions: ['txt'],
    );
    if (picked == null) return;
    final buf = StringBuffer();
    for (final s in _segments) {
      buf.writeln('${_fmtClock(s.startMs)}  ${s.text}');
      if (s.translation != null) buf.writeln('  → ${s.translation}');
    }
    await File(picked).writeAsString(buf.toString(), flush: true);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('backed up to $picked')));
  }

  /// Clear makes a NEW session: auto-save the current transcript before
  /// wiping, so nothing is lost (mimiuchi saveHistory semantics).
  Future<void> _clearForNewSession() async {
    _autoSaveTimer?.cancel();
    await _flushAutoSave();
    if (_segments.isNotEmpty) await _saveSession();
    if (!mounted) return;
    for (final t in _fadeTimers.values) {
      t.cancel();
    }
    _fadeTimers.clear();
    _invalidateCardGeneration();
    setState(() {
      _segments.clear();
      _fadedSegments.clear();
      _sessionName = '';
      _autoSessionName = '';
      _contentVersion = 0;
      _autoSavedContentVersion = 0;
      _liveWallStartMs = 0;
      _cards = const [];
      _followTranscript = true;
      _showJumpToLatest = false;
    });
  }

  /// Furigana/pinyin-annotated transcript row when the global reading
  /// style is on and the text contains CJK; plain selectable text
  /// otherwise. [scale] multiplies the base size (user transcript
  /// text-size setting).
  Widget _annotatedIfEnabled(
    BuildContext context,
    SpeechSegment seg, {
    double scale = 1.0,
    int? index,
  }) {
    final appState = context.read<AppState>();
    final style = appState.readingStyle;
    final base = fs(context, 14, 'sentences') * scale;
    final hasCjk = seg.text.runes.any(
      (c) =>
          (c >= 0x4E00 && c <= 0x9FFF) ||
          (c >= 0x3040 && c <= 0x30FF) ||
          (c >= 0xAC00 && c <= 0xD7AF),
    );
    if (_editing) {
      final editIndex = index ?? _segments.indexOf(seg);
      return TextFormField(
        key: ValueKey('speechEdit_$editIndex'),
        initialValue: seg.text,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        style: TextStyle(fontSize: base, height: 1.5),
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
        ),
        onChanged: (value) {
          // Write through without setState: rebuilding on each
          // keystroke would reset the field's selection. Copy, save
          // and card generation all read _segments, so they see the
          // correction as soon as the user makes it.
          if (editIndex >= 0 && editIndex < _segments.length) {
            _segments[editIndex] = _segments[editIndex].copyWith(text: value);
            _contentChanged();
          }
        },
      );
    }
    if (style == 'off' || !hasCjk) {
      return SelectableText(
        contextMenuBuilder: AppContextMenu.editable,
        seg.text,
        style: TextStyle(fontSize: base, height: 1.5),
      );
    }
    return AnnotatedLine(
      text: seg.text,
      appState: appState,
      fontSize: base,
      weight: FontWeight.normal,
    );
  }

  String _fmtClock(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours.toString().padLeft(2, '0');
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  /// Wall-clock time of a segment that started [startMs] into the
  /// session — the "uptime" column of a mimiuchi log. When idle (loaded
  /// sessions), only the elapsed offset exists, so the wall clock shows
  /// the segment's start offset alone.
  String _uptimeAt(int startMs) {
    // The wall-clock instant the segment began: session start plus the
    // offset into it. A loaded session has no wall clock, so the label
    // falls back to the elapsed offset.
    if (_liveWallStartMs == 0) return _fmtClock(startMs);
    final at = DateTime.fromMillisecondsSinceEpoch(_liveWallStartMs + startMs);
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Wall-clock epoch ms when the live session started; 0 when idle.
  int _liveWallStartMs = 0;
}

class _SpeechCardJob {
  _SpeechCardJob({
    required this.text,
    required this.language,
    required this.epoch,
  });

  final String text;
  final String language;
  final int epoch;
  final Completer<int> completer = Completer<int>();
}

/// Compact word card for the speech tab's auto-generated deck: word,
/// reading/definition first line, source tag. Tap copies the word.
class _SpeechCard extends StatelessWidget {
  final AnalyzedWord word;
  final VoidCallback? onTap;

  const _SpeechCard({required this.word, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reading =
        word.reading ??
        (word.mdbgData?.pinyin.isNotEmpty ?? false
            ? word.mdbgData!.pinyin
            : null);
    final localDefinition = word.localDefinitions.isNotEmpty
        ? (word.localDefinitions.first['definition']?.toString() ?? '')
        : '';
    final definition = localDefinition.isNotEmpty
        ? localDefinition
        : (word.ichiMoeDefinitions.isNotEmpty
              ? word.ichiMoeDefinitions.first
              : (word.mdbgData?.definitions.isNotEmpty ?? false
                    ? word.mdbgData!.definitions.first
                    : (word.wiktionaryDefinitions.isNotEmpty
                          ? word.wiktionaryDefinitions.first
                          : '')));

    return Card(
      elevation: 0,
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: theme.colorScheme.outline.withValues(alpha: 0.15),
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                word.word,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (reading != null && reading.isNotEmpty)
                Text(
                  reading,
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              if (definition.isNotEmpty)
                Text(
                  definition,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.2,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Transcript-only fullscreen view (speech tab "fullscreen" option):
/// recording controls collapse into a slim overlay row, all remaining
/// space goes to the transcript at the user's text scale, with the
/// same furigana/pinyin annotation and timestamp toggles as the
/// inline view. Auto-updates while the parent session is live because
/// segments stream in through the shared service.
class _ImmersiveTranscriptScreen extends StatefulWidget {
  const _ImmersiveTranscriptScreen({
    required this.segments,
    required this.service,
    required this.liveWallStartMs,
    this.onSave,
    this.sidePane,
  });

  final List<SpeechSegment> segments;
  final Future<void> Function()? onSave;
  final SpeechService service;
  final int liveWallStartMs;

  /// The split pane that was open when fullscreen was entered.
  ///
  /// Fullscreen is a route, and a route covers the whole window: the
  /// pane underneath used to vanish the moment it was pushed. Keeping
  /// the pane's content and drawing it beside the transcript preserves
  /// the user's layout instead of silently dropping it.
  final Widget? sidePane;

  @override
  State<_ImmersiveTranscriptScreen> createState() =>
      _ImmersiveTranscriptScreenState();
}

class _ImmersiveTranscriptScreenState
    extends State<_ImmersiveTranscriptScreen> {
  int _lastSeen = 0;

  /// Polls for new segments: the parent's list grows through the
  /// service, and this route has no way to be told.
  Timer? _pollTimer;

  bool _followTranscript = true;
  bool _showJumpToLatest = false;

  @override
  void initState() {
    super.initState();
    _lastSeen = widget.segments.length;
    _scrollController.addListener(_onTranscriptScroll);
    _pollTimer = Timer.periodic(const Duration(milliseconds: 500), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (widget.segments.length != _lastSeen) {
        // Capture this before the new row changes maxScrollExtent.
        final follow = _followTranscript && _atTranscriptBottom;
        _lastSeen = widget.segments.length;
        setState(() {});
        if (follow) _scrollToEnd();
      }
    });
  }

  List<SpeechSegment> get _visibleSegments {
    final filter = context.read<AppState>().speechTextFilterRegExp;
    if (filter == null) return widget.segments;
    return [
      for (final segment in widget.segments)
        if (filter.hasMatch(segment.text)) segment,
    ];
  }

  Future<void> _copyAll() async {
    final text = _visibleSegments.map((s) => s.text).join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('copied the transcript')));
  }

  Future<void> _saveSession() async {
    await widget.onSave?.call();
  }

  final ScrollController _scrollController = ScrollController();

  bool get _atTranscriptBottom {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;
    return position.maxScrollExtent - position.pixels < 96;
  }

  void _onTranscriptScroll() {
    if (!_scrollController.hasClients) return;
    final away = !_atTranscriptBottom;
    _followTranscript = !away;
    if (away != _showJumpToLatest && mounted) {
      setState(() => _showJumpToLatest = away);
    }
  }

  /// Keep a bottom-pinned view pinned; explicit requests also re-enable
  /// following after the user has scrolled back through history.
  void _scrollToEnd() {
    _followTranscript = true;
    if (_showJumpToLatest && mounted) {
      setState(() => _showJumpToLatest = false);
    } else {
      _showJumpToLatest = false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _scrollController.removeListener(_onTranscriptScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// Transcript, plus whatever split pane was open when fullscreen was
  /// entered, side by side.
  ///
  /// The transcript takes the space it needs and the pane the rest: a
  /// window too narrow for both drops the pane rather than squeezing
  /// the transcript to an unreadable column.
  Widget _buildBody(
    AppState appState,
    ThemeData theme,
    double scale,
    bool recording,
  ) {
    final segments = _visibleSegments;
    if (segments.isNotEmpty &&
        _followTranscript &&
        !_scrollController.hasClients) {
      // Route transitions can build the list after initState's first
      // post-frame callback. Schedule from the list's own build instead.
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd());
    }
    final list = segments.isEmpty
        ? Center(
            child: Text(
              AppLocalizations.of(context)!.speechEmpty,
              style: TextStyle(
                fontSize: 14 * scale.clamp(1.0, 1.4),
                color: theme.colorScheme.outline,
              ),
            ),
          )
        : ListView.builder(
            key: const Key('immersiveTranscriptList'),
            controller: _scrollController,
            padding: const EdgeInsets.all(16),
            itemCount: segments.length,
            itemBuilder: (context, index) {
              final seg = segments[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _segmentTile(appState, theme, scale, seg),
              );
            },
          );
    final transcript = Stack(
      children: [
        list,
        if (_showJumpToLatest)
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.small(
              key: const Key('immersiveJumpToLatestButton'),
              onPressed: _scrollToEnd,
              tooltip: 'Jump to the latest segment',
              child: const Icon(Icons.vertical_align_bottom),
            ),
          ),
      ],
    );

    final pane = widget.sidePane;
    if (pane == null) return transcript;

    return LayoutBuilder(
      builder: (context, constraints) {
        // A pane needs a minimum width to be usable; below it, showing
        // it squeezed would be worse than hiding it.
        if (constraints.maxWidth < 620) return transcript;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: transcript),
            VerticalDivider(width: 1, color: theme.dividerColor),
            SizedBox(width: 320, child: pane),
          ],
        );
      },
    );
  }

  /// One transcript row: the timestamps and the annotated text.
  Widget _segmentTile(
    AppState appState,
    ThemeData theme,
    double scale,
    SpeechSegment seg,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (appState.speechShowTimestamps)
          Row(
            children: [
              Text(
                _fmtClock(seg.startMs),
                style: TextStyle(
                  fontSize: 11 * scale.clamp(1.0, 1.4),
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: 6),
              // System time the segment started at, next to the offset
              // into the session — the same pair the inline view shows.
              Text(
                _uptimeAt(seg.startMs),
                style: TextStyle(
                  fontSize: 10 * scale.clamp(1.0, 1.4),
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                ),
              ),
            ],
          ),
        _annotate(
          context,
          seg,
          appState,
          base: fs(context, 18, 'sentences') * scale,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final theme = Theme.of(context);
    final scale = appState.speechTextScale;
    final recording = widget.service.isRecording;

    return Scaffold(
      // Esc / F11 leave the fullscreen transcript from here too: the
      // route owns the keys while it is on top, so the inline screen's
      // KeyboardListener never sees them.
      body: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
          const SingleActivator(LogicalKeyboardKey.f11): () =>
              Navigator.pop(context),
          const SingleActivator(LogicalKeyboardKey.equal): () =>
              _nudgeTextScale(appState, 1),
          const SingleActivator(LogicalKeyboardKey.minus): () =>
              _nudgeTextScale(appState, -1),
          // Enter jumps to the newest segment: the view opens at the
          // top of a long transcript, and pressing the record key
          // means "where did it get to".
          const SingleActivator(LogicalKeyboardKey.enter): _scrollToEnd,
          const SingleActivator(LogicalKeyboardKey.keyA, control: true):
              _copyAll,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _saveSession,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              toolbarHeight: 44,
              title: Text(
                recording ? '● live' : 'Transcript',
                style: TextStyle(
                  fontSize: 13,
                  color: recording ? Colors.redAccent : null,
                ),
              ),
              actions: [
                // Copy the whole transcript, and save the session:
                // fullscreen used to have no way to do either.
                IconButton(
                  key: const Key('immersiveCopyButton'),
                  icon: const Icon(Icons.copy_all, size: 18),
                  tooltip: 'Copy all',
                  onPressed: widget.segments.isEmpty ? null : _copyAll,
                ),
                IconButton(
                  key: const Key('immersiveSaveButton'),
                  icon: const Icon(Icons.save, size: 18),
                  tooltip: 'Save session',
                  onPressed: widget.segments.isEmpty ? null : _saveSession,
                ),
                IconButton(
                  icon: Icon(
                    appState.speechShowTimestamps
                        ? Icons.schedule
                        : Icons.schedule_outlined,
                    size: 18,
                  ),
                  tooltip: appState.speechShowTimestamps
                      ? 'Hide timestamps'
                      : 'Show timestamps',
                  onPressed: () => appState.setSpeechShowTimestamps(
                    !appState.speechShowTimestamps,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.format_size, size: 18),
                  tooltip: 'Transcript text size',
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (dialogCtx) => AlertDialog(
                      title: const Text('Transcript text size'),
                      content: StatefulBuilder(
                        builder: (ctx, setDialog) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Slider(
                              value: appState.speechTextScale,
                              min: 0.8,
                              max: 3.0,
                              divisions: 22,
                              label:
                                  '${appState.speechTextScale.toStringAsFixed(1)}x',
                              onChanged: (v) {
                                setDialog(() => appState.setSpeechTextScale(v));
                              },
                            ),
                            Text(
                              '${appState.speechTextScale.toStringAsFixed(1)}x',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogCtx).pop(),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Exit fullscreen',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            body: _buildBody(appState, theme, scale, recording),
          ),
        ),
      ),
    );
  }

  /// Step the transcript scale by [step] tenths.
  void _nudgeTextScale(AppState appState, int step) {
    final next = (appState.speechTextScale + step * 0.1).clamp(0.8, 3.0);
    appState.setSpeechTextScale(next);
  }

  Widget _annotate(
    BuildContext context,
    SpeechSegment seg,
    AppState appState, {
    required double base,
  }) {
    final hasCjk = seg.text.runes.any(
      (c) =>
          (c >= 0x4E00 && c <= 0x9FFF) ||
          (c >= 0x3040 && c <= 0x30FF) ||
          (c >= 0xAC00 && c <= 0xD7AF),
    );
    if (appState.readingStyle == 'off' || !hasCjk) {
      return SelectableText(
        contextMenuBuilder: AppContextMenu.editable,
        seg.text,
        style: TextStyle(fontSize: base, height: 1.6),
      );
    }
    return AnnotatedLine(
      text: seg.text,
      appState: appState,
      fontSize: base,
      weight: FontWeight.w500,
    );
  }

  String _fmtClock(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours.toString().padLeft(2, '0');
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  /// System time the segment started at (session start + offset).
  String _uptimeAt(int startMs) {
    if (widget.liveWallStartMs == 0) return _fmtClock(startMs);
    final at = DateTime.fromMillisecondsSinceEpoch(
      widget.liveWallStartMs + startMs,
    );
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

/// The divider between the two side-by-side speech columns: grab it and
/// drag to resize, double-click to reset to an even split.
class _SideBySideDivider extends StatelessWidget {
  const _SideBySideDivider({
    super.key,
    required this.onDrag,
    required this.onReset,
  });

  /// Called with the horizontal drag delta, in logical pixels.
  final ValueChanged<double> onDrag;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (details) => onDrag(details.primaryDelta ?? 0),
        onDoubleTap: onReset,
        child: Container(
          width: 6,
          color: Theme.of(context).dividerColor,
          alignment: Alignment.center,
          child: Container(
            width: 2,
            height: 32,
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    );
  }
}
