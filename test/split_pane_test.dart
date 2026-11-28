// The shell keeps Settings in the top-right corner and lets any nav
// screen (plus Settings) open in a side pane without leaving the app.
// These tests cover the registry and the shell interactions that used to
// require a full desktop/multi-window setup.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/clipboard_manager_service.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/core/services/live_ocr/live_ocr_controller.dart';
import 'package:lang/core/services/storage_service.dart';
import 'package:lang/data/repositories/srs_service.dart' as legacy_srs;
import 'package:lang/domain/entities/ai_message.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/domain/repositories/ai_repository.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/main.dart';
import 'package:lang/presentation/nav_destinations.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/providers/user_profile_provider.dart';
import 'package:lang/presentation/screens/analyze_screen.dart';
import 'package:lang/presentation/screens/settings_screen.dart';
import 'package:lang/presentation/screens/srs/sheets/add_card_sheet.dart';
import 'package:lang/presentation/screens/srs_screen.dart';
import 'package:lang/presentation/screens/study_screen.dart';

import 'golden/test_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Golden baselines need real glyphs; widget tests default to Ahem.
    await loadAppFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HistoryService.instance.resetForTest();
  });

  group('split pane registry', () {
    test('Settings is available to split panes but not the bottom bar', () {
      expect(navDestinations.map((d) => d.route), isNot(contains('settings')));
      expect(splitPaneDestinations.map((d) => d.route), contains('settings'));
      expect(splitPaneDestinations.length, navDestinations.length + 1);
      expect(splitPaneDestination('settings'), isNotNull);
      expect(splitPaneDestination('nope'), isNull);
    });
  });

  testWidgets('corner settings button and split pane launcher are present', (
    tester,
  ) async {
    await pumpShell(tester);

    expect(
      find.descendant(
        of: find.ancestor(
          of: find.byTooltip('Split pane'),
          matching: find.byType(AppBar),
        ),
        matching: find.byTooltip('Settings'),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Split pane'), findsOneWidget);

    final shellAppBar = find.ancestor(
      of: find.byTooltip('Split pane'),
      matching: find.byType(AppBar),
    );
    final appBar = tester.getRect(shellAppBar);
    final split = tester.getRect(find.byTooltip('Split pane'));
    final settingsFinder = find.descendant(
      of: shellAppBar,
      matching: find.byTooltip('Settings'),
    );
    final settings = tester.getRect(settingsFinder);
    expect(settings.center.dx, greaterThan(split.center.dx));
    expect((settings.center.dy - split.center.dy).abs(), lessThan(2));
    expect(appBar.right - settings.right, lessThan(80));
  });

  testWidgets('a screen can be opened in and closed from the side pane', (
    tester,
  ) async {
    await pumpShell(tester);

    await tester.tap(find.byTooltip('Split pane'));
    await pumpFrames(tester, 4);
    expect(find.text('Open in split pane'), findsOneWidget);

    // Settings is pinned at the top of the split menu.
    await tester.tap(find.text('Settings'));
    await pumpFrames(tester);
    expect(find.byType(SettingsScreen), findsOneWidget);

    final pane = tester.getRect(find.byType(SettingsScreen));
    expect(pane.left, greaterThan(1274 / 2));
    expect(pane.right, closeTo(1274, 1));
    expect(pane.width, greaterThanOrEqualTo(260));
    expect(pane.width, lessThanOrEqualTo(720));

    await tester.tap(find.byTooltip('Close split pane'));
    await pumpFrames(tester);
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('the corner settings button still opens Settings', (
    tester,
  ) async {
    await pumpShell(tester);

    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.byTooltip('Split pane'),
          matching: find.byType(AppBar),
        ),
        matching: find.byTooltip('Settings'),
      ),
    );
    await pumpFrames(tester);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('IPC navigation issued before the shell mounts is replayed', (
    tester,
  ) async {
    MainNavigationShell.navigateForIpc('srs', action: 'add-card');
    await pumpShell(tester, shellKey: GlobalKey());

    expect(find.byType(SRSScreen), findsOneWidget);
    expect(find.byType(AddCardSheet), findsOneWidget);
  });

  testWidgets('IPC navigation switches screens and opens SRS add card', (
    tester,
  ) async {
    await pumpShell(tester);

    MainNavigationShell.navigateForIpc('study');
    await pumpFrames(tester, 20);
    expect(find.byType(StudyScreen), findsOneWidget);

    MainNavigationShell.navigateForIpc('srs', action: 'add-card');
    await pumpFrames(tester, 20);
    expect(find.byType(SRSScreen), findsOneWidget);
    expect(find.byType(AddCardSheet), findsOneWidget);

    MainNavigationShell.navigateForIpc('analyze');
    await pumpFrames(tester, 20);
    expect(find.byType(AnalyzeScreen), findsOneWidget);
    expect(find.byType(AddCardSheet), findsNothing);
  });

  testWidgets('golden: shell with Settings in the side pane', (tester) async {
    final shellKey = GlobalKey();
    await pumpShell(tester, shellKey: shellKey);

    await tester.tap(find.byTooltip('Split pane'));
    await pumpFrames(tester, 4);
    await tester.tap(find.text('Settings'));
    await pumpFrames(tester);

    expect(find.byType(SettingsScreen), findsOneWidget);
    await expectLater(
      find.byKey(shellKey),
      matchesGoldenFile('goldens/split_pane_shell.png'),
    );
  });
}

Future<void> pumpFrames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> pumpShell(WidgetTester tester, {Key? shellKey}) async {
  // A split pane needs room; the default 800x600 test surface leaves
  // the analyze screen's empty state only ~250px tall.
  await tester.binding.setSurfaceSize(const Size(1274, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final storage = StorageService();
  await storage.init();
  final appState = AppState(storage);
  final srs = legacy_srs.SRSService(storage);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        ChangeNotifierProvider<AnalyzerProvider>.value(
          value: AnalyzerProvider(),
        ),
        ChangeNotifierProvider<AiProvider>.value(
          value: AiProvider(_NoopAiRepository()),
        ),
        ChangeNotifierProvider<legacy_srs.SRSService>.value(value: srs),
        ChangeNotifierProvider<UserProfileProvider>.value(
          value: UserProfileProvider(),
        ),
        ChangeNotifierProvider<ClipboardManagerService>.value(
          value: ClipboardManagerService(),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: MainNavigationShell(
          key: shellKey,
          liveOcrController: LiveOcrController(),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
}

class _NoopAiRepository implements AiRepository {
  @override
  Future<String> generateText(
    String prompt,
    String provider, {
    String? apiKey,
    Map<String, dynamic>? responseSchema,
  }) async => '';
  @override
  Future<String> generateImage(
    String prompt, {
    String? negativePrompt,
    String? apiKey,
  }) async => '';
  @override
  Future<String> translate(
    String text,
    String targetLang, {
    String? apiKey,
  }) async => '';
  @override
  Future<String> summarize(String text, {String? apiKey}) async => '';
  @override
  Future<List<Map<String, String>>> breakdown(
    String text, {
    String? apiKey,
  }) async => [];
  @override
  Future<String> extractTextFromImage(
    String imageBase64, {
    String? prompt,
    String? apiKey,
  }) async => '';
  @override
  Future<List<Map<String, String>>> getCustomPrompts() async => [];
  @override
  Future<void> saveCustomPrompt(String name, String prompt) async {}
  @override
  Future<void> deleteCustomPrompt(String name) async {}
  @override
  Future<void> saveMessage(AiMessage message) async {}
  @override
  Future<List<AiMessage>> getHistory() async => [];
  @override
  Future<void> clearHistory() async {}
}
