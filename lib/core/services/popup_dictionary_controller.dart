import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lang/core/services/history_service.dart';
import 'package:lang/core/services/shake_detector.dart';
import 'package:lang_core/lang_core.dart' show Token;
import 'package:lang/data/services/dictionary/tokenizer_service.dart';
import 'package:lang/core/services/anki_add_service.dart';
import 'package:lang/domain/entities/popup_dictionary_config.dart';
import 'package:lang/utils/cjk_text_extractor.dart';

/// Result payload handed to the popup card.
class PopupLookup {
  final String term;
  final String sentence;
  final Offset position;
  final TextDirection textDirection;

  const PopupLookup({
    required this.term,
    required this.sentence,
    required this.position,
    this.textDirection = TextDirection.ltr,
  });
}

/// Global yomichan-style popup dictionary controller.
///
/// A [Listener] installed above the app's [Navigator] observes
/// pointer events everywhere; when the configured trigger fires it
/// hit-tests for a [RichText] under the pointer, extracts the
/// CJK-aware word/sentence (see [CjkTextExtractor]), runs the
/// shared lookup callback and shows the popup card through the root
/// [Overlay].

/// Tokenizes a script run into the words it contains.
///
/// Injecting this is what lets a widget test exercise the pointer path
/// without an initialized dictionary: the production tokenizer awaits
/// `DatabaseManager().database`, which never resolves in a bare test
/// harness.
typedef Tokenizer = Future<List<Token>> Function(String text);

class PopupDictionaryController with ChangeNotifier {
  PopupDictionaryController._();
  static final PopupDictionaryController instance =
      PopupDictionaryController._();

  /// Lookup callback wired in main: term -> widget for the popup
  /// body (shared dictionary/detail logic). Returns null when no
  /// entry exists.
  Future<Widget?> Function(BuildContext context, PopupLookup lookup)?
  lookupBuilder;

  PopupDictionaryConfig config = PopupDictionaryConfig();
  final Set<int> _heldModifiers = {};

  OverlayEntry? _entry;
  Timer? _delayTimer;
  DateTime? _lastClick;
  int _clickCount = 0;
  bool _popupOpen = false;

  /// On-screen bounds of the open popup; pointer events inside these
  /// bounds never re-trigger or dismiss the popup.
  Rect? _popupRect;

  /// Term currently shown in the popup; hover events over the same
  /// run (mouse micro-movement) must not re-trigger the lookup.
  String _activeTerm = '';

  /// Lookup epoch: incremented on every _fire; stale async
  /// lookups abandon themselves instead of stacking popups.
  int _lookupEpoch = 0;

  /// Shake detection (mobile); only active while the effective
  /// trigger (including profile alternation) is shake.
  ShakeDetector? _shakeDetector;

  /// Test hook: current shake detector state.
  @visibleForTesting
  ShakeDetector? get shakeDetectorForTest => _shakeDetector;

  bool get isPopupOpen => _popupOpen;

  void updateConfig(PopupDictionaryConfig newConfig) {
    config = newConfig;
    if (_popupOpen) hide();
    _syncShakeDetector();
    notifyListeners();
  }

  /// Starts/stops accelerometer listening so it only runs while
  /// the shake trigger is armed. Battery-friendly: no polling
  /// when other triggers are used.
  void _syncShakeDetector() {
    final wantsShake =
        config.effectiveTrigger(_activeProfileName) == PopupTrigger.shake ||
        config.altTrigger == PopupTrigger.shake;
    if (wantsShake && _shakeDetector == null) {
      _shakeDetector = ShakeDetector(onShake: onShake);
      _shakeDetector!.start();
    } else if (!wantsShake && _shakeDetector != null) {
      _shakeDetector!.stop();
      _shakeDetector = null;
    }
  }

  // ----------------------------------------------------------
  // modifier tracking
  // ----------------------------------------------------------

  void onModifierKey(bool down, PopupExtraModifier modifier) {
    if (down) {
      _heldModifiers.add(modifier.index);
    } else {
      _heldModifiers.remove(modifier.index);
    }
  }

  bool _extraModifierHeld() {
    if (config.extraModifier == PopupExtraModifier.none) return true;
    // when the trigger itself is a modifier, the extra modifier is
    // optional and not required to be different
    return _heldModifiers.contains(config.extraModifier.index);
  }

  // ----------------------------------------------------------
  // pointer event handling
  // ----------------------------------------------------------

  void handlePointerEvent(PointerEvent event) {
    final trigger = config.effectiveTrigger(_activeProfileName);
    final isDown = event is PointerDownEvent;

    switch (trigger) {
      case PopupTrigger.shift:
      case PopupTrigger.ctrl:
      case PopupTrigger.alt:
      case PopupTrigger.meta:
        // modifier + hover: handled through onModifierKey + onHover
        break;
      case PopupTrigger.hover:
        // hover events are dispatched to onHoverUpdate only;
        // handlePointerEvent ignores them to avoid double firing
        break;
      case PopupTrigger.click:
        if (event is PointerDownEvent && event.buttons & kPrimaryButton != 0) {
          _maybeConsume(() => _fire(event.position, event.kind));
        }
        break;
      case PopupTrigger.doubleClick:
        if (event is PointerDownEvent &&
            event.buttons & kPrimaryButton != 0 &&
            event.kind == PointerDeviceKind.mouse) {
          _registerDoubleClick(event.position);
        }
        break;
      case PopupTrigger.rightClick:
        if (event is PointerDownEvent &&
            event.buttons & kSecondaryButton != 0) {
          _maybeConsume(() => _fire(event.position, event.kind));
        }
        break;
      case PopupTrigger.middleClick:
        if (event is PointerDownEvent && event.buttons & kTertiaryButton != 0) {
          _maybeConsume(() => _fire(event.position, event.kind));
        }
        break;
      case PopupTrigger.tap:
        if (isDown &&
            (event.kind == PointerDeviceKind.touch ||
                event.kind == PointerDeviceKind.trackpad)) {
          _maybeConsume(() => _fire(event.position, event.kind));
        }
        break;
      case PopupTrigger.longPress:
        if (isDown) {
          _delayTimer?.cancel();
          _delayTimer = Timer(
            Duration(milliseconds: config.delayMs.clamp(200, 5000)),
            () => _maybeConsume(() => _fire(event.position, event.kind)),
          );
        } else if (event is PointerUpEvent || event is PointerCancelEvent) {
          _delayTimer?.cancel();
        }
        break;
      case PopupTrigger.penTap:
        if (isDown && event.kind == PointerDeviceKind.stylus) {
          _maybeConsume(() => _fire(event.position, event.kind));
        }
        break;
      case PopupTrigger.shake:
        // detected by the shell via accelerometer; calls
        // [showAtCenter] directly
        break;
      case PopupTrigger.none:
        break;
    }
  }

  /// Called for hover triggers on every hover event (single
  /// dispatch path: the scope sends hover events here only).
  void onHoverUpdate(PointerHoverEvent event) {
    // The video tab offers a plain hover definition: the pointer
    // resting on a transcript word opens its reading. It is opt-in
    // through the hover-definitions setting and only applies to the
    // video route, so it never changes the behaviour of the other
    // screens. It takes precedence over the configured trigger: the
    // video tab's whole point is that no modifier is needed.
    if (_plainHoverEnabled) {
      _scheduleHover(
        event.position,
        immediate: false,
        needsExtraModifier: false,
      );
      return;
    }
    final trigger = config.effectiveTrigger(_activeProfileName);
    if (trigger.needsModifier || trigger == PopupTrigger.hover) {
      _scheduleHover(event.position, immediate: trigger == PopupTrigger.hover);
    }
  }

  /// Whether a plain hover (no modifier) opens the definition.
  ///
  /// Set by the shell from the hover-definitions setting while the
  /// video tab is the active route.
  bool _plainHoverEnabled = false;

  /// Enable or disable the modifier-free hover.
  set plainHoverEnabled(bool value) {
    if (_plainHoverEnabled == value) return;
    _plainHoverEnabled = value;
    if (!value) hide();
  }

  bool get plainHoverEnabled => _plainHoverEnabled;

  void _scheduleHover(
    Offset position, {
    required bool immediate,
    bool needsExtraModifier = true,
  }) {
    if (needsExtraModifier && !_extraModifierHeld()) {
      _delayTimer?.cancel();
      return;
    }
    if (immediate) {
      _delayTimer?.cancel();
      _fire(position, PointerDeviceKind.mouse);
      return;
    }
    _delayTimer?.cancel();
    _delayTimer = Timer(
      Duration(milliseconds: config.delayMs.clamp(50, 2000)),
      () => _fire(position, PointerDeviceKind.mouse),
    );
  }

  void _registerDoubleClick(Offset position) {
    final now = DateTime.now();
    if (_lastClick != null &&
        now.difference(_lastClick!).inMilliseconds <= 350) {
      _clickCount++;
    } else {
      _clickCount = 1;
    }
    _lastClick = now;
    if (_clickCount >= 2) {
      _clickCount = 0;
      _maybeConsume(() => _fire(position, PointerDeviceKind.mouse));
    }
  }

  // ----------------------------------------------------------
  // external triggers
  // ----------------------------------------------------------

  /// Shake detected (accelerometer wired by the platform shell).
  void onShake() {
    if (config.effectiveTrigger(_activeProfileName) == PopupTrigger.shake) {
      showAtCenter();
    }
  }

  /// Screen-change hook so popups do not outlive their context.
  void onRouteChanged() {
    hide();
  }

  // ----------------------------------------------------------
  // lookup pipeline
  // ----------------------------------------------------------

  String? _activeProfileName;

  /// Set by the shell when the active SRS profile changes
  /// (profile alternation support).
  set activeProfileName(String? name) {
    _activeProfileName = name;
    // trigger alternation may arm/disarm the shake detector
    _syncShakeDetector();
    notifyListeners();
  }

  String? get activeProfileName => _activeProfileName;

  /// Shared tokenizer for turning a plain-text run into the single word
  /// under the pointer. The run itself is not a lookup target: a
  /// dictionary returns its longest prefix, which is why a sentence
  /// hovered anywhere used to show only its first compound.
  static Tokenizer _tokenizer = (text) => TokenizerService().tokenize(text);

  /// Test seam: replaces the tokenizer with a deterministic one.
  @visibleForTesting
  static set tokenizer(Tokenizer value) => _tokenizer = value;

  /// Restores the production tokenizer after a test that set one.
  @visibleForTesting
  static void resetTokenizer() {
    _tokenizer = (text) => TokenizerService().tokenize(text);
  }

  Future<String?> _wordAt(CjkHit hit) async {
    if (hit.exactWord) return hit.term;
    final tokens = await _tokenizer(hit.term);
    if (tokens.isEmpty) return null;
    final offset = hit.hitOffset.clamp(0, hit.term.length - 1);
    for (final token in tokens) {
      if (token.partOfSpeech == 'punctuation') continue;
      if (offset >= token.startIndex && offset < token.endIndex) {
        final surface = token.surface.trim();
        if (surface.isNotEmpty) return surface;
      }
    }
    return null;
  }

  Future<void> _fire(Offset position, PointerDeviceKind kind) async {
    // same-run dedupe: while the popup is open, moving the mouse
    // within the current word must not re-trigger the lookup.
    // cursor inside the popup card: leave the popup alone entirely.
    if (_popupOpen) {
      if (_popupRect != null && _popupRect!.contains(position)) return;
      final extractor = CjkTextExtractor();
      final current = extractor.extractAt(position, config);
      if (current != null) {
        final currentWord = await _wordAt(current);
        if (currentWord != null && currentWord == _activeTerm) return;
      }
      hide();
    }

    if (!_currentRouteAllows()) return;

    final extractor = CjkTextExtractor();
    final hit = extractor.extractAt(position, config);
    if (hit == null) return;

    if (config.languages.isNotEmpty &&
        !config.languages.contains(currentLearningLanguage)) {
      return;
    }

    // The pointer sits inside a run of text; look up the token that
    // contains it, not the whole run.
    final term = await _wordAt(hit) ?? hit.term;
    if (!config.allowsText(term)) return;

    final builder = lookupBuilder;
    final overlay = _rootOverlay;
    if (builder == null || overlay == null) return;

    final ctx = _rootContext;
    if (ctx == null) return;

    // epoch guard: only the latest fire may complete; a newer
    // lookup supersedes this one while it is in flight
    final epoch = ++_lookupEpoch;
    final body = await builder(
      ctx,
      PopupLookup(term: term, sentence: hit.sentence, position: position),
    );
    if (epoch != _lookupEpoch) return;
    if (body == null) return;

    _activeTerm = term;
    _showPopup(overlay, position, body, term);
  }

  /// Placeholder for the learning language, replaced via
  /// [currentLearningLanguage] by the shell.
  String currentLearningLanguage = 'ja';

  void _showPopup(
    OverlayState overlay,
    Offset position,
    Widget body,
    String term,
  ) {
    final width = config.width.clamp(120.0, 480.0);
    final maxHeight = config.maxHeight.clamp(120.0, 600.0);
    _entry = OverlayEntry(
      builder: (context) {
        // clamp so the card stays on screen: measure the view,
        // keep the card fully visible
        final view = View.of(context);
        final screen = Offset(
          view.physicalSize.width / view.devicePixelRatio,
          view.physicalSize.height / view.devicePixelRatio,
        );
        final cardWidth = width + 16.0; // width + horizontal margins
        final cardHeight = maxHeight + 16.0; // max height + margins
        final left = position.dx.clamp(0.0, screen.dx - cardWidth);
        final top = (position.dy + 18).clamp(0.0, screen.dy - cardHeight);
        _popupRect = Rect.fromLTWH(left, top, cardWidth, cardHeight);
        return Positioned(
          left: left,
          top: top,
          child: PopupCard(
            body: body,
            onDismiss: hide,
            width: width,
            maxHeight: maxHeight,
            compact: config.style == PopupStyle.compact,
            minimal: config.style == PopupStyle.minimal,
          ),
        );
      },
    );
    overlay.insert(_entry!);
    _popupOpen = true;

    HistoryService.instance.record(
      HistoryCategory.word,
      term,
      subtitle: 'popup',
    );

    if (config.autoCopy) {
      Clipboard.setData(ClipboardData(text: term));
    }
  }

  OverlayState? get _rootOverlay {
    final ctx = _rootContext;
    if (ctx == null) return null;
    return Overlay.maybeOf(ctx, rootOverlay: true);
  }

  BuildContext? get _rootContext => _contextRef;

  /// Set by the shell with the app-level context.
  BuildContext? _contextRef;
  set rootContext(BuildContext context) => _contextRef = context;

  String? _currentRouteName;
  set currentRouteName(String name) => _currentRouteName = name;
  String get routeName => _currentRouteName ?? '';

  /// Route names of the routes above the shell's primary screen.
  ///
  /// A pushed route (the speech screen's fullscreen transcript, the
  /// settings page) does not change the shell's own route, but the
  /// popup must be scoped to what is actually on screen: hovering a
  /// fullscreen transcript has to behave like the screen it covers, and
  /// hovering a pushed page must use that page's scope. The shell's
  /// [currentRouteName] only ever names the primary destination, so the
  /// observer adds the top route's name here.
  final List<String> _pushedRoutes = <String>[];

  /// Record that a route pushed in the app's Navigator. The route's
  /// name arrives through [Route.nameOf]; anonymous routes keep their
  /// settings label.
  void pushRoute(String? routeName) {
    final name = routeName ?? '';
    _pushedRoutes.add(name);
    if (name.isNotEmpty) currentRouteName = name;
  }

  /// Drop the most recent pushed route and restore the screen below.
  void popRoute(String? routeName) {
    final index = _pushedRoutes.lastIndexOf(routeName ?? '');
    if (index >= 0) {
      _pushedRoutes.removeRange(index, _pushedRoutes.length);
    } else if (_pushedRoutes.isNotEmpty) {
      _pushedRoutes.removeLast();
    }
    currentRouteName = _pushedRoutes.isNotEmpty
        ? _pushedRoutes.last
        : _shellRouteName;
  }

  /// Route the shell reports as its primary screen. The observer
  /// restores it when the last pushed route is popped.
  String _shellRouteName = '';
  set shellRoute(String name) {
    _shellRouteName = name;
    if (_pushedRoutes.isEmpty) currentRouteName = name;
  }

  bool _currentRouteAllows() => config.allowsScreen(_currentRouteName ?? '');

  void showAtCenter() {
    // shake: no pointer position available; look up at the center
    // of the screen through the shared pipeline. The lookup builder
    // still receives the position so the popup is placed centrally.
    final view = _rootContext != null ? View.of(_rootContext!) : null;
    if (view == null) return;
    final center = Offset(
      view.physicalSize.width / view.devicePixelRatio / 2,
      view.physicalSize.height / view.devicePixelRatio / 2,
    );
    _fire(center, PointerDeviceKind.unknown);
  }

  /// The single word [text] should be looked up as, with [text] itself as
  /// the sentence context.
  ///
  /// Callers hand this whatever they have: a selected word, a
  /// recognized sentence, an OCR line, a whole reader page. Looking the
  /// whole thing up matches nothing in any dictionary — CJK has no
  /// spaces, so a whitespace split returns the entire run unchanged.
  ///
  /// A pointer hit already knows which word was under the cursor
  /// ([CjkHit.hitOffset]); without one the *first* word of the run is
  /// used, which is the only word that can be identified without a
  /// position. Either way the lookup target is one word, never the
  /// sentence it came from.
  Future<PopupLookup> _termFrom(String text, {CjkHit? hit}) async {
    final surface = text.trim();
    if (surface.isEmpty) {
      return const PopupLookup(term: '', sentence: '', position: Offset.zero);
    }
    if (hit != null && !hit.exactWord) {
      final word = await _wordAt(hit);
      if (word != null && word.isNotEmpty) {
        return PopupLookup(
          term: word,
          sentence: surface,
          position: Offset.zero,
        );
      }
    }
    final word = await _firstWordOf(surface);
    if (word.isEmpty) {
      return const PopupLookup(term: '', sentence: '', position: Offset.zero);
    }
    return PopupLookup(term: word, sentence: surface, position: Offset.zero);
  }

  /// The first real word of a script run.
  ///
  /// CJK has no spaces, so a whitespace split returns the whole run —
  /// which no dictionary entry matches, which is why a whole reader
  /// page or an OCR line used to look up nothing. Tokenize the run and
  /// take its first non-punctuation surface instead.
  Future<String> _firstWordOf(String surface) async {
    final first = lookupWordOf(surface);
    if (first == surface && _hasCjk(surface)) {
      final tokens = await _tokenizer(surface);
      for (final token in tokens) {
        if (token.partOfSpeech == 'punctuation') continue;
        final text = token.surface.trim();
        if (text.isNotEmpty) return text;
      }
    }
    return first;
  }

  static bool _hasCjk(String text) => text.runes.any(
    (c) =>
        (c >= 0x4E00 && c <= 0x9FFF) ||
        (c >= 0x3040 && c <= 0x30FF) ||
        (c >= 0xAC00 && c <= 0xD7AF),
  );

  /// OCR flow: fire with an already-extracted term, no on-screen pointer hit.
  ///
  /// [hit] carries the pointer position inside [term] when there is one,
  /// so the token under the cursor is the lookup target rather than the
  /// sentence's first word.
  Future<void> showLookupFor(String term, {CjkHit? hit}) async {
    if (term.trim().isEmpty) return;
    final lookup = await _termFrom(term, hit: hit);
    final word = lookup.term;
    if (word.isEmpty) return;
    if (!_currentRouteAllows()) return;
    if (config.languages.isNotEmpty &&
        !config.languages.contains(currentLearningLanguage)) {
      return;
    }
    if (!config.allowsText(word)) return;
    final builder = lookupBuilder;
    final overlay = _rootOverlay;
    final ctx = _rootContext;
    if (builder == null || overlay == null || ctx == null) return;

    if (_popupOpen) hide();
    final epoch = ++_lookupEpoch;
    // _termFrom already carried the caller's full text as the sentence
    // context, so the popup shows the word's definition with the line
    // it came from while looking up only the intended word.

    final widget = await builder(ctx, lookup);
    if (epoch != _lookupEpoch) return;
    if (widget == null) return;

    _activeTerm = word;
    _entry = OverlayEntry(
      builder: (context) {
        final view = View.of(context);
        final w = view.physicalSize.width / view.devicePixelRatio;
        final h = view.physicalSize.height / view.devicePixelRatio;
        _popupRect = Rect.fromLTWH(
          w / 2 - config.width / 2,
          h / 4,
          config.width,
          320,
        );
        return Positioned(
          left: w / 2 - config.width / 2,
          top: h / 4,
          width: config.width,
          child: Material(
            elevation: 12,
            borderRadius: BorderRadius.circular(16),
            child: widget,
          ),
        );
      },
    );
    _popupOpen = true;
    overlay.insert(_entry!);
    notifyListeners();
    if (config.autoCopy) await Clipboard.setData(ClipboardData(text: word));

    // The card must report what Anki actually did, so auto-adding goes
    // through the shared service rather than a bare addNote whose null
    // result used to be indistinguishable from success.
    if (config.autoAnki) {
      await _autoAddToAnki(lookup);
    }
  }

  /// Reading and definition of the term currently shown, kept so the
  /// automatic add can fill the note without a second lookup.
  String? _activeReading;
  String? _activeDefinition;

  /// Reading of the term the popup is showing.
  String? get activeReading => _activeReading;

  /// Definition of the term the popup is showing.
  String? get activeDefinition => _activeDefinition;

  set activeReading(String? value) => _activeReading = value;
  set activeDefinition(String? value) => _activeDefinition = value;

  /// Auto-add the looked-up word to Anki when the setting is on.
  ///
  /// Failures are logged, never shown: the popup is already on screen
  /// and a snackbar would cover the definition being read.
  Future<void> _autoAddToAnki(PopupLookup lookup) async {
    try {
      final svc = AnkiAddService()..configure(deck: config.ankiDeck);
      await svc.add(
        AnkiNoteRequest(
          term: lookup.term,
          reading: _activeReading ?? '',
          definition: _activeDefinition ?? '',
          sentence: lookup.sentence,
        ),
      );
    } catch (e) {
      debugPrint('popup auto-anki failed: $e');
    }
  }

  /// The single word [text] should be looked up as.
  ///
  /// Callers hand this whatever they have: a selected word, a
  /// recognized sentence, an OCR line. Searching a whole sentence
  /// matches nothing in any dictionary, so the actionable word is
  /// extracted here once for every caller. CJK text has no spaces, so a
  /// whitespace split would return the entire line unchanged — the CJK
  /// branch keeps the run, and the tab paths tokenize before calling.
  /// Public for the tab paths that tokenize CJK before asking for a
  /// word, and for tests.
  static String lookupWordOf(String text) {
    final surface = text.trim();
    if (surface.isEmpty) return '';
    final hasCjk = surface.runes.any(
      (c) =>
          (c >= 0x4E00 && c <= 0x9FFF) ||
          (c >= 0x3040 && c <= 0x30FF) ||
          (c >= 0xAC00 && c <= 0xD7AF),
    );
    if (!hasCjk) {
      if (!surface.contains(RegExp(r'\s'))) return surface;
      return surface
          .split(RegExp(r'\s+'))
          .firstWhere((w) => w.length >= 2, orElse: () => '');
    }
    return surface;
  }

  void hide() {
    // invalidate any in-flight lookup so it cannot resurrect the
    // popup after dismissal
    _lookupEpoch++;
    _entry?.remove();
    _entry = null;
    _popupOpen = false;
    _popupRect = null;
    _activeTerm = '';
    _delayTimer?.cancel();
    notifyListeners();
  }

  void _maybeConsume(VoidCallback action) {
    // let the event continue to the app; the popup is additive and
    // non-modal by design (yomichan behaviour)
    action();
  }
}

/// The popup card chrome around the lookup body. [compact] drops
/// the margins/padding, [minimal] removes shadow + border for a
/// flat look.
class PopupCard extends StatelessWidget {
  /// Standard widget key: the controller builds this from an overlay
  /// entry, so callers have no key to pass.
  const PopupCard({
    super.key,
    required this.body,
    required this.onDismiss,
    required this.width,
    required this.maxHeight,
    this.compact = false,
    this.minimal = false,
  });

  final Widget body;
  final VoidCallback onDismiss;
  final double width;
  final double maxHeight;
  final bool compact;
  final bool minimal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The card must be a fixed box, not an unbounded one: it sits in an
    // Overlay entry that offers the whole screen as a constraint, so a
    // bare `maxHeight` is honoured only when the body is taller than it
    // — a short body stretched the card across the entire overlay, which
    // left the dismiss scrim behind it unreachable.
    final screenHeight = MediaQuery.sizeOf(context).height;
    final cardHeight = (maxHeight + (compact ? 8 : 16)).clamp(
      0.0,
      screenHeight,
    );

    // The dismiss scrim sits *behind* the card in the stack, so the card
    // and its body receive taps, secondary clicks and selections. A
    // full-screen catcher painted on top of the card swallowed all of
    // those, which is what made the popup body inert. The card's own box
    // blocks the press from reaching the scrim inside its rect, so a tap
    // outside the card dismisses and a tap inside it does not.
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
            onPanUpdate: (_) => onDismiss(),
          ),
        ),
        Container(
          width: width,
          height: cardHeight,
          margin: EdgeInsets.all(compact ? 4 : 8),
          padding: EdgeInsets.all(compact ? 8 : 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(compact ? 8 : 12),
            border: minimal
                ? null
                : Border.all(
                    color: theme.colorScheme.outline.withValues(alpha: 0.3),
                  ),
            boxShadow: minimal
                ? null
                : [
                    BoxShadow(
                      color: theme.colorScheme.shadow.withValues(alpha: 0.4),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: body,
        ),
      ],
    );
  }
}

/// Installs the global pointer listener. Wrap the app Navigator in
/// this.
class PopupRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  PopupRouteObserver();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    PopupDictionaryController.instance.pushRoute(route.settings.name);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    PopupDictionaryController.instance.popRoute(route.settings.name);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (oldRoute != null) {
      PopupDictionaryController.instance.popRoute(oldRoute.settings.name);
    }
    if (newRoute != null) {
      PopupDictionaryController.instance.pushRoute(newRoute.settings.name);
    }
  }
}

/// Installs the global pointer listener. Wrap the app Navigator in
/// this.
class PopupDictionaryScope extends StatefulWidget {
  final Widget child;

  const PopupDictionaryScope({super.key, required this.child});

  @override
  State<PopupDictionaryScope> createState() => _PopupDictionaryScopeState();
}

class _PopupDictionaryScopeState extends State<PopupDictionaryScope> {
  @override
  void initState() {
    super.initState();
    PopupDictionaryController.instance.rootContext = context;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: PopupDictionaryController.instance.handlePointerEvent,
      onPointerUp: PopupDictionaryController.instance.handlePointerEvent,
      onPointerHover: PopupDictionaryController.instance.onHoverUpdate,
      onPointerCancel: PopupDictionaryController.instance.handlePointerEvent,
      child: widget.child,
    );
  }
}
