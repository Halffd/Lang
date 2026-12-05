import 'dart:convert';

import 'package:lang/domain/entities/yomitan_options.dart';

/// Reads the Yomitan extension settings export into the app's
/// [YomitanOptions] model.
///
/// The exported file is the extension's own storage dump: a top-level
/// object with `version`, `date`, `manifest` and an `options` object
/// holding `global`, `profiles[]` and `profileCurrent`. Each profile's
/// `options` groups settings the way Yomitan does (`general`,
/// `scanning`, `parsing`, `clipboard`, `audio`, `anki`, ...), which is
/// a different shape and different key names from the app's model, so
/// every field goes through this adapter instead of a blind
/// `fromJson`.
///
/// The result is the app's own option tree; unsupported keys are
/// ignored, and unknown profile groups never fail the import.
class YomitanSettingsAdapter {
  const YomitanSettingsAdapter._();

  /// Convert a decoded Yomitan export into [YomitanOptions].
  ///
  /// Returns null when [root] is not a settings export at all (no
  /// `options` object), so callers can tell "this is not a Yomitan
  /// settings file" from "this file had no usable settings".
  static YomitanOptions? fromJson(Map<String, dynamic> root) {
    final options = root['options'];
    if (options is! Map) return null;
    final profilesRaw = options['profiles'];
    if (profilesRaw is! List || profilesRaw.isEmpty) return null;

    final profiles = <YomitanProfile>[];
    for (final raw in profilesRaw) {
      if (raw is! Map) continue;
      final profileOptions = raw['options'];
      if (profileOptions is! Map) continue;
      profiles.add(_profileFromJson(raw.cast<String, dynamic>()));
    }
    if (profiles.isEmpty) return null;

    final result = YomitanOptions();
    result.profiles = profiles;
    final current = options['profileCurrent'];
    result.activeProfileIndex = current is int
        ? current.clamp(0, profiles.length - 1)
        : 0;
    return result;
  }

  /// Parse a Yomitan settings file's contents. Same null contract as
  /// [fromJson]; a malformed body also yields null.
  static YomitanOptions? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return fromJson(decoded.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  static YomitanProfile _profileFromJson(Map<String, dynamic> raw) {
    final options = (raw['options'] as Map).cast<String, dynamic>();
    final profile = YomitanProfile(raw['name']?.toString() ?? 'Imported');

    _applyIfPresent(options, 'general', (g) {
      profile.general.enabled = _bool(g['enable']) ?? profile.general.enabled;
      final maxResults = _int(g['maxResults']);
      if (maxResults != null) {
        profile.general.maximumNumberOfResults = maxResults;
      }
      final popupWidth = _num(g['popupWidth']);
      if (popupWidth != null) profile.searchWindow.width = popupWidth;
      final popupHeight = _num(g['popupHeight']);
      if (popupHeight != null) profile.searchWindow.height = popupHeight;
      // Yomitan keeps the appearance options inside "general"
      profile.general.showWelcomeGuide =
          _bool(g['showGuide']) ?? profile.general.showWelcomeGuide;
      profile.appearance.compactTags =
          _bool(g['compactTags']) ?? profile.appearance.compactTags;
      profile.appearance.compactGlossaries =
          _glossaryLayoutIsCompact(g['glossaryLayoutMode']) ??
          profile.appearance.compactGlossaries;
      profile.appearance.theme =
          _themePreset(g['popupTheme']) ?? profile.appearance.theme;
    });

    _applyIfPresent(options, 'scanning', (s) {
      profile.scanning.scanDelay =
          _int(s['delay']) ?? profile.scanning.scanDelay;
      profile.scanning.selectMatchedText =
          _bool(s['selectText']) ?? profile.scanning.selectMatchedText;
      profile.scanning.wildcardScanning =
          _bool(s['alphanumeric']) ?? profile.scanning.wildcardScanning;
      profile.scanning.scanWithoutMouseMove =
          _bool(s['scanWithoutMousemove']) ??
          profile.scanning.scanWithoutMouseMove;
      profile.scanning.layoutAwareScanning =
          _bool(s['layoutAwareScan']) ?? profile.scanning.layoutAwareScanning;
      profile.scanning.deepContentScanning =
          _bool(s['deepDomScan']) ?? profile.scanning.deepContentScanning;
      profile.scanning.normalizeCssZoom =
          _bool(s['normalizeCssZoom']) ?? profile.scanning.normalizeCssZoom;
      profile.scanning.textScanLength =
          _int(s['length']) ?? profile.scanning.textScanLength;
      profile.scanning.autoHideResults =
          _bool(s['autoHideResults']) ?? profile.scanning.autoHideResults;
      final hideDelay = _int(s['hideDelay']);
      if (hideDelay != null) profile.scanning.autoHideDelay = hideDelay;
      profile.popupBehavior.hidePopupOnCursorExit =
          _bool(s['hidePopupOnCursorExit']) ??
          profile.popupBehavior.hidePopupOnCursorExit;
      final exitDelay = _int(s['hidePopupOnCursorExitDelay']);
      if (exitDelay != null) {
        profile.popupBehavior.hidePopupOnCursorExitDelay = exitDelay;
      }
      final nesting = _int(s['popupNestingMaxDepth']);
      if (nesting != null && nesting > 0) {
        profile.popupBehavior.maximumNumberOfChildPopups = nesting;
      }
      profile.popupBehavior.allowScanningSearchPage =
          _bool(s['enableOnSearchPage']) ??
          profile.popupBehavior.allowScanningSearchPage;
      profile.popupBehavior.allowScanningPopupContent =
          _bool(s['enableOnPopupExpressions']) ??
          profile.popupBehavior.allowScanningPopupContent;
    });

    _applyIfPresent(options, 'parsing', (p) {
      profile.textParsing.parseInternalParser =
          _bool(p['enableScanningParser']) ??
          profile.textParsing.parseInternalParser;
      profile.textParsing.parseMecab =
          _bool(p['enableMecabParser']) ?? profile.textParsing.parseMecab;
      profile.textParsing.showSpaceBetweenParsedWords =
          _bool(p['termSpacing']) ??
          profile.textParsing.showSpaceBetweenParsedWords;
    });

    _applyIfPresent(options, 'sentenceParsing', (s) {
      profile.textParsing.sentenceScanningExtent =
          _int(s['scanExtent']) ?? profile.textParsing.sentenceScanningExtent;
      final chars = _terminationCharacters(s['terminationCharacters']);
      if (chars != null) {
        profile.textParsing.sentenceTerminationCharacters = chars;
        profile.scanning.sentenceTerminationCharacters = chars;
      }
    });

    _applyIfPresent(options, 'clipboard', (c) {
      profile.clipboard.enableBackgroundMonitoring =
          _bool(c['enableBackgroundMonitor']) ??
          profile.clipboard.enableBackgroundMonitoring;
      profile.clipboard.enableSearchPageMonitoring =
          _bool(c['enableSearchPageMonitor']) ??
          profile.clipboard.enableSearchPageMonitoring;
      // Yomitan has replace/append like the app's ClipboardSearchMode;
      // autoSearchContent is the on/off of the whole clipboard lookup
      final autoSearch = _bool(c['autoSearchContent']);
      if (autoSearch == false) {
        profile.clipboard.searchMode = ClipboardSearchMode.replace;
      }
      final maxLength = _int(c['maximumSearchLength']);
      if (maxLength != null) {
        profile.clipboard.maximumSearchTextLength = maxLength;
      }
    });

    _applyIfPresent(options, 'audio', (a) {
      profile.audio.enabled = _bool(a['enabled']) ?? profile.audio.enabled;
      profile.audio.autoPlaySearchResultAudio =
          _bool(a['autoPlay']) ?? profile.audio.autoPlaySearchResultAudio;
      // Yomitan keeps volume as 0..100
      final volume = _num(a['volume']);
      if (volume != null) profile.audio.volume = volume / 100;
      final sources = (a['sources'] as List?)
          ?.whereType<Map>()
          .map((s) => s['type']?.toString() ?? '')
          .where((t) => t.isNotEmpty)
          .toList();
      if (sources != null && sources.isNotEmpty) {
        profile.audio.sources = sources;
      }
    });

    _applyIfPresent(options, 'anki', (k) {
      profile.anki.enabled = _bool(k['enable']) ?? profile.anki.enabled;
      final server = _str(k['server']);
      if (server != null) profile.anki.serverAddress = server;
      final tags = _str(k['tags']);
      if (tags != null) profile.anki.tags = tags;
      final apiKey = _str(k['apiKey']);
      if (apiKey != null) profile.anki.apiKey = apiKey;
      profile.anki.checkForCardDuplicates =
          _bool(k['checkForDuplicates']) ?? profile.anki.checkForCardDuplicates;
      profile.anki.suspendNewCards =
          _bool(k['suspendNewCards']) ?? profile.anki.suspendNewCards;
      profile.anki.showCardTagsAndFlags =
          _bool(k['displayTagsAndFlags']) ?? profile.anki.showCardTagsAndFlags;
      profile.anki.forceSyncOnAddingCard =
          _bool(k['forceSync']) ?? profile.anki.forceSyncOnAddingCard;
      final scope = _str(k['duplicateScope']);
      if (scope != null) {
        profile.anki.duplicateScope = scope == 'global'
            ? DuplicateScope.global
            : DuplicateScope.deck;
      }
      final behavior = _str(k['duplicateBehavior']);
      if (behavior != null) {
        profile.anki.duplicateAction = switch (behavior) {
          'overwrite' => DuplicateAction.overwrite,
          'new' => DuplicateAction.createDuplicate,
          _ => DuplicateAction.prevent,
        };
      }
      final format = (k['screenshot'] as Map?)?['format'];
      if (format is String) {
        profile.anki.screenshotFormat = switch (format) {
          'png' => ScreenshotFormat.png,
          'webp' => ScreenshotFormat.webp,
          _ => ScreenshotFormat.jpg,
        };
      }
      final downloadTimeout = _int(k['downloadTimeout']);
      if (downloadTimeout != null) {
        profile.anki.idleDownloadTimeoutMs = downloadTimeout;
      }
    });

    _applyDictionaryOptions(profile, options);

    return profile;
  }

  /// Yomitan's `dictionaries` list carries per-dictionary options the
  /// lookup path honours (enable, secondary searches, collapsible
  /// definitions, de-inflections, alias). Order in the list is the
  /// priority order, so index 0 comes first.
  static void _applyDictionaryOptions(
    YomitanProfile profile,
    Map<String, dynamic> options,
  ) {
    final dicts = options['dictionaries'];
    if (dicts is! List || dicts.isEmpty) return;
    for (var i = 0; i < dicts.length; i++) {
      final entry = dicts[i];
      if (entry is! Map) continue;
      final name = entry['name']?.toString();
      if (name == null || name.isEmpty) continue;
      final s = profile.dictionarySettings.forDictionary(name);
      final enabled = entry['enabled'];
      if (enabled is bool) s.enabled = enabled;
      final priority = entry['priority'];
      if (priority is int) s.priority = priority;
      final alias = entry['alias'];
      if (alias is String && alias.isNotEmpty && alias != name) s.alias = alias;
      final secondary = entry['allowSecondarySearches'];
      if (secondary is bool) s.allowSecondarySearches = secondary;
      final collapsible = entry['definitionsCollapsible'];
      if (collapsible is String) s.definitionsCollapsible = collapsible;
      final deinflect = entry['useDeinflections'];
      if (deinflect is bool) s.useDeinflections = deinflect;
    }
  }

  /// Yomitan stores termination characters as pairs of opening and
  /// closing characters; the app keeps one flat list of characters.
  static List<String>? _terminationCharacters(Object? raw) {
    if (raw is! List) return null;
    final chars = <String>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      if (entry['enabled'] == false) continue;
      for (final key in const ['character1', 'character2']) {
        final c = entry[key];
        if (c is String && c.isNotEmpty && !chars.contains(c)) chars.add(c);
      }
    }
    return chars.isEmpty ? null : chars;
  }

  static void _applyIfPresent(
    Map<String, dynamic> options,
    String key,
    void Function(Map<String, dynamic>) apply,
  ) {
    final group = options[key];
    if (group is Map) apply(group.cast<String, dynamic>());
  }

  /// True when Yomitan's glossary layout collapses long definitions.
  static bool? _glossaryLayoutIsCompact(Object? value) =>
      value is String ? value != 'default' : null;

  static ThemePreset? _themePreset(Object? value) {
    if (value is! String) return null;
    return switch (value) {
      'dark' => ThemePreset.dark,
      'light' => ThemePreset.light,
      'black' => ThemePreset.black,
      _ => ThemePreset.defaultTheme,
    };
  }

  static bool? _bool(Object? v) => v is bool ? v : null;
  static int? _int(Object? v) => v is int ? v : null;
  static double? _num(Object? v) => v is num ? v.toDouble() : null;
  static String? _str(Object? v) => v is String ? v : null;
}
