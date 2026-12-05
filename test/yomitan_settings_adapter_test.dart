import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/data/services/yomitan_settings_adapter.dart';
import 'package:lang/domain/entities/yomitan_options.dart';

void main() {
  Map<String, dynamic> export({
    String name = 'Default JP',
    bool autoSearchContent = true,
    int maximumSearchLength = 100000,
    bool enableBackgroundMonitor = false,
    Object? terminationCharacters,
  }) {
    return {
      'version': 0,
      'options': {
        'profileCurrent': 0,
        'global': {'database': {}},
        'profiles': [
          {
            'name': name,
            'options': {
              'general': {
                'enable': false,
                'maxResults': 12,
                'popupWidth': 350,
                'popupHeight': 320,
                'showGuide': true,
                'compactTags': true,
                'glossaryLayoutMode': 'compact',
                'popupTheme': 'dark',
              },
              'scanning': {
                'delay': 70,
                'length': 12,
                'selectText': true,
                'deepDomScan': true,
                'scanWithoutMousemove': true,
                'hidePopupOnCursorExit': false,
                'popupNestingMaxDepth': 4,
                'enableOnSearchPage': true,
                'enableOnPopupExpressions': true,
                'alphanumeric': false,
                'autoHideResults': true,
                'hideDelay': 250,
                'hidePopupOnCursorExitDelay': 600,
              },
              'parsing': {
                'enableScanningParser': true,
                'enableMecabParser': true,
                'termSpacing': true,
              },
              'sentenceParsing': {
                'scanExtent': 64,
                'terminationCharacters': terminationCharacters ?? 'ignored',
              },
              'dictionaries': [
                {
                  'name': 'Jitendex',
                  'enabled': false,
                  'priority': 3,
                  'alias': 'JD',
                  'allowSecondarySearches': false,
                  'definitionsCollapsible': 'collapsed',
                  'useDeinflections': false,
                },
                {'name': 'Kanjium', 'enabled': true},
              ],
              'clipboard': {
                'enableBackgroundMonitor': enableBackgroundMonitor,
                'enableSearchPageMonitor': true,
                'autoSearchContent': autoSearchContent,
                'maximumSearchLength': maximumSearchLength,
              },
              'audio': {
                'enabled': true,
                'volume': 50,
                'autoPlay': false,
                'sources': [
                  {'type': 'text-to-speech'},
                  {'type': 'jpod101'},
                ],
              },
              'anki': {
                'enable': true,
                'server': 'http://127.0.0.1:8765',
                'tags': 'lang',
                'apiKey': 'secret',
                'checkForDuplicates': true,
                'suspendNewCards': true,
                'displayTagsAndFlags': true,
                'forceSync': false,
                'duplicateScope': 'deck-root',
                'duplicateBehavior': 'new',
                'screenshot': {'format': 'png'},
              },
            },
          },
        ],
      },
    };
  }

  test('a real Yomitan settings export imports into the app options', () {
    final file = File(
      '${Platform.environment['HOME']}/repos/bin/'
      'yomitan-settings-2026-05-10-08-12-15.json',
    );
    if (!file.existsSync()) {
      // no export available here: the synthetic export covers the code
      return;
    }
    final options = YomitanSettingsAdapter.decode(file.readAsStringSync());
    expect(options, isNotNull);
    expect(options!.profiles.length, greaterThan(1));
    // the current profile carries the import
    final profile = options.activeProfile;
    expect(profile.scanning.textScanLength, 12);
    expect(profile.scanning.autoHideDelay, 80);
    expect(profile.popupBehavior.hidePopupOnCursorExitDelay, 200);
    expect(profile.appearance.theme, ThemePreset.dark);
    expect(profile.appearance.compactGlossaries, isTrue);
    expect(profile.general.showWelcomeGuide, isFalse);
    // the export lists its dictionaries with per-dictionary options
    expect(
      profile.dictionarySettings.forDictionary('Kanjium').useDeinflections,
      isTrue,
    );
    expect(profile.dictionarySettings.forDictionary('Kanjium').enabled, isTrue);
    expect(profile.audio.volume, inInclusiveRange(0, 1));
    expect(profile.anki.serverAddress, isNotEmpty);
  });

  test('scanning and parsing settings map across', () {
    final options = YomitanSettingsAdapter.fromJson(export())!;
    final profile = options.activeProfile;
    expect(profile.general.enabled, isFalse);
    expect(profile.general.maximumNumberOfResults, 12);
    expect(profile.searchWindow.width, 350);
    expect(profile.scanning.scanDelay, 70);
    expect(profile.scanning.textScanLength, 12);
    expect(profile.scanning.selectMatchedText, isTrue);
    expect(profile.scanning.deepContentScanning, isTrue);
    expect(profile.scanning.scanWithoutMouseMove, isTrue);
    expect(profile.scanning.scanModifierKey, ScanModifierKey.shift);
    expect(profile.popupBehavior.maximumNumberOfChildPopups, 4);
    expect(profile.popupBehavior.allowScanningSearchPage, isTrue);
    expect(profile.textParsing.parseMecab, isTrue);
    expect(profile.textParsing.showSpaceBetweenParsedWords, isTrue);
    expect(profile.textParsing.sentenceScanningExtent, 64);
    // hide timing, which the app previously ignored
    expect(profile.scanning.autoHideResults, isTrue);
    expect(profile.scanning.autoHideDelay, 250);
    expect(profile.popupBehavior.hidePopupOnCursorExitDelay, 600);
  });

  test('appearance options come from yomitan general group', () {
    final options = YomitanSettingsAdapter.fromJson(export())!;
    expect(options.activeProfile.general.showWelcomeGuide, isTrue);
    expect(options.activeProfile.appearance.compactTags, isTrue);
    expect(options.activeProfile.appearance.compactGlossaries, isTrue);
    expect(options.activeProfile.appearance.theme, ThemePreset.dark);
  });

  test('per-dictionary options map, priority follows list order', () {
    final options = YomitanSettingsAdapter.fromJson(export())!;
    final settings = options.activeProfile.dictionarySettings;

    final jd = settings.forDictionary('Jitendex');
    expect(jd.enabled, isFalse);
    expect(jd.priority, 3);
    expect(jd.alias, 'JD');
    expect(jd.allowSecondarySearches, isFalse);
    expect(jd.definitionsCollapsible, 'collapsed');
    expect(jd.useDeinflections, isFalse);

    // a dictionary absent from the options list keeps its defaults
    final plain = settings.forDictionary('Kanjium');
    expect(plain.enabled, isTrue);
    expect(plain.allowSecondarySearches, isTrue);
    expect(plain.definitionsCollapsible, 'not-collapsible');
  });

  test('popup size and audio volume convert to app units', () {
    final options = YomitanSettingsAdapter.fromJson(export())!;
    expect(options.activeProfile.searchWindow.height, 320);
    // yomitan 0..100 -> app 0..1
    expect(options.activeProfile.audio.volume, 0.5);
    expect(options.activeProfile.audio.sources, ['text-to-speech', 'jpod101']);
  });

  test('termination character pairs flatten to a character list', () {
    final options = YomitanSettingsAdapter.fromJson(
      export(
        terminationCharacters: [
          {'enabled': true, 'character1': '「', 'character2': '」'},
          {'enabled': false, 'character1': '（', 'character2': '）'},
        ],
      ),
    )!;
    expect(options.activeProfile.textParsing.sentenceTerminationCharacters, [
      '「',
      '」',
    ]);
    expect(options.activeProfile.scanning.sentenceTerminationCharacters, [
      '「',
      '」',
    ]);
  });

  test('clipboard settings map to the app clipboard options', () {
    final options = YomitanSettingsAdapter.fromJson(
      export(autoSearchContent: false, maximumSearchLength: 1234),
    )!;
    final clipboard = options.activeProfile.clipboard;
    expect(clipboard.enableSearchPageMonitoring, isTrue);
    expect(clipboard.enableBackgroundMonitoring, isFalse);
    expect(clipboard.maximumSearchTextLength, 1234);
    expect(clipboard.searchMode, ClipboardSearchMode.replace);
  });

  test('anki settings map to the app anki options', () {
    final options = YomitanSettingsAdapter.fromJson(export())!;
    final anki = options.activeProfile.anki;
    expect(anki.enabled, isTrue);
    expect(anki.serverAddress, 'http://127.0.0.1:8765');
    expect(anki.tags, 'lang');
    expect(anki.apiKey, 'secret');
    expect(anki.checkForCardDuplicates, isTrue);
    expect(anki.suspendNewCards, isTrue);
    expect(anki.showCardTagsAndFlags, isTrue);
    expect(anki.forceSyncOnAddingCard, isFalse);
    expect(anki.duplicateScope, DuplicateScope.deck);
    expect(anki.duplicateAction, DuplicateAction.createDuplicate);
    expect(anki.screenshotFormat, ScreenshotFormat.png);
  });

  test('non-settings files are rejected instead of crashing', () {
    expect(YomitanSettingsAdapter.fromJson({'version': 1}), isNull);
    expect(YomitanSettingsAdapter.fromJson({'options': 'nope'}), isNull);
    expect(YomitanSettingsAdapter.decode('not json at all {'), isNull);
    expect(
      YomitanSettingsAdapter.fromJson({
        'options': {'profiles': []},
      }),
      isNull,
    );
  });
}
