// Screen-wide search: the overlay opened from the top bar (and Ctrl+K)
// queries every installed dictionary without disturbing the current
// screen, and hands the tapped hit to the search screen.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lang/database/database_manager.dart';
import 'package:lang/database/schema.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/main.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/presentation/providers/user_profile_provider.dart';
import 'package:lang/presentation/screens/search_screen.dart';
import 'package:lang/presentation/widgets/global_search_overlay.dart';
import 'package:lang/core/services/clipboard_manager_service.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/core/services/live_ocr/live_ocr_controller.dart';
import 'package:lang/core/services/storage_service.dart';
import 'package:lang/data/repositories/srs_service.dart' as legacy_srs;
import 'package:lang/domain/entities/ai_message.dart';
import 'package:lang/domain/repositories/ai_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  // The no-isolate factory keeps its futures on the test isolate, so
  // they complete under the widget tester's fake clock (the isolate
  // factory's background isolate never runs there).
  databaseFactory = databaseFactoryFfiNoIsolate;

  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await DatabaseSchema.onCreate(db, DatabaseSchema.currentVersion);
    await db.insert('dictionaries', {
      'id': 1,
      'name': 'JMdict',
      'title': 'JMdict',
      'enabled': 1,
      'imported_at': 0,
    });
    DatabaseManager.setTestDatabase(db);
  });

  tearDown(() async {
    DatabaseManager.clearTestDatabase();
    await db.close();
  });

  Future<void> addEntry(String term, String reading, String definition) async {
    await db.insert('entries', {
      'dictionary_id': 1,
      'term': term,
      'reading': reading,
      'definitions': definition,
      'popularity': 100,
    });
  }

  /// Advance the widget clock past the overlay's debounce and let the
  /// dictionary lookup complete.
  Future<void> runLookup(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  Future<WidgetTester> pumpOverlay(
    WidgetTester tester, {
    VoidCallback? onClose,
  }) async {
    final appState = AppState(StorageService());
    await appState.storageService.init();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          ChangeNotifierProvider<AnalyzerProvider>.value(
            value: AnalyzerProvider(),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: GlobalSearchOverlay(onClose: onClose ?? () {})),
        ),
      ),
    );
    return tester;
  }

  group('global search overlay', () {
    testWidgets('opens with the prompt and an empty query', (tester) async {
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Search every installed dictionary for a word, reading, or definition',
        ),
        findsOneWidget,
      );
      expect(find.text('No matches'), findsNothing);
    });

    testWidgets('finds an entry by its exact term', (tester) async {
      await addEntry('食べる', 'たべる', 'to eat');
      await addEntry('飲む', 'のむ', 'to drink');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '食べる');
      await runLookup(tester);

      final listFinder = find.byType(ListView);
      expect(
        find.descendant(of: listFinder, matching: find.text('食べる  (たべる)')),
        findsOneWidget,
      );
      expect(listFinder, findsWidgets);
      expect(find.textContaining('to eat'), findsOneWidget);
      expect(find.textContaining('飲む'), findsNothing);
    });

    testWidgets('finds an entry by reading', (tester) async {
      await addEntry('食べる', 'たべる', 'to eat; to have a meal');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'たべる');
      await runLookup(tester);

      expect(find.text('食べる  (たべる)'), findsOneWidget);
    });

    testWidgets('finds an entry by a word in its definition', (tester) async {
      await addEntry('猫', 'ねこ', 'cat; feline animal');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'feline');
      await runLookup(tester);

      expect(find.textContaining('猫'), findsOneWidget);
    });

    testWidgets('reports no matches for a term no dictionary holds', (
      tester,
    ) async {
      await addEntry('食べる', 'たべる', 'to eat');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'zzzznotaterm');
      await runLookup(tester);

      expect(find.text('No matches'), findsOneWidget);
    });

    testWidgets('clearing the query returns to the prompt', (tester) async {
      await addEntry('食べる', 'たべる', 'to eat');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '食べる');
      await runLookup(tester);
      expect(find.textContaining('to eat'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '');
      await runLookup(tester);
      expect(
        find.text(
          'Search every installed dictionary for a word, reading, or definition',
        ),
        findsOneWidget,
      );
    });

    testWidgets('tapping a hit hands its term to the search screen', (
      tester,
    ) async {
      addTearDown(() => SearchScreen.pendingQuery = null);
      await addEntry('食べる', 'たべる', 'to eat');
      await pumpOverlay(tester);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '食べる');
      await runLookup(tester);

      await tester.tap(find.textContaining('to eat'));
      await runLookup(tester);

      // The search screen consumes SearchScreen.pendingQuery in its
      // own initState, so the handoff is observed by the route it
      // pushes, not by the field still holding the term.
      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets('tapping a hit also closes the overlay', (tester) async {
      var closeCalls = 0;
      await addEntry('食べる', 'たべる', 'to eat');
      await pumpOverlay(tester, onClose: () => closeCalls++);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '食べる');
      await runLookup(tester);

      await tester.tap(find.textContaining('to eat'));
      await tester.pumpAndSettle();

      expect(closeCalls, 1);
    });

    testWidgets('the close button dismisses the overlay', (tester) async {
      var closeCalls = 0;
      await pumpOverlay(tester, onClose: () => closeCalls++);
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(closeCalls, 1);
    });
  });

  group('global search in the shell', () {
    /// Pump the real shell so the top bar and its actions are present.
    Future<void> pumpShell(WidgetTester tester) async {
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
            home: MainNavigationShell(liveOcrController: LiveOcrController()),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    setUp(() {
      HistoryService.instance.resetForTest();
    });

    testWidgets('the top bar carries a search action', (tester) async {
      await pumpShell(tester);

      expect(find.byTooltip('Search everywhere'), findsOneWidget);
      // it stays in the bar, to the left of the split-pane launcher
      final search = tester.getRect(find.byTooltip('Search everywhere'));
      final split = tester.getRect(find.byTooltip('Split pane'));
      expect(search.center.dx, lessThan(split.center.dx));
      expect((search.center.dy - split.center.dy).abs(), lessThan(2));
    });

    testWidgets('tapping it opens the overlay', (tester) async {
      await pumpShell(tester);
      expect(find.byType(GlobalSearchOverlay), findsNothing);

      await tester.tap(find.byTooltip('Search everywhere'));
      await tester.pumpAndSettle();

      expect(find.byType(GlobalSearchOverlay), findsOneWidget);
      expect(
        find.text(
          'Search every installed dictionary for a word, reading, or definition',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the overlay closes again from the top bar', (tester) async {
      await pumpShell(tester);

      await tester.tap(find.byTooltip('Search everywhere'));
      await tester.pumpAndSettle();
      expect(find.byType(GlobalSearchOverlay), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.byType(GlobalSearchOverlay), findsNothing);
    });

    testWidgets('Ctrl+K opens the overlay', (tester) async {
      await pumpShell(tester);
      expect(find.byType(GlobalSearchOverlay), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();

      expect(find.byType(GlobalSearchOverlay), findsOneWidget);
    });
  });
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
