// Analyze screen pagination: reaching the bottom of the result list
// turns the page on its own, so a long text does not need the user to
// hunt for a pager control, and every page is served from the analysis
// the provider already holds (no re-analysis, no frame-long stall).

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/storage_service.dart';
import 'package:lang/data/repositories/srs_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/screens/analyze_screen.dart';

void main() {
  late StorageService storage;
  late SRSService srs;
  late AppState appState;
  late AnalyzerProvider provider;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    srs = SRSService(storage);
    await srs.initialize();
    appState = AppState(storage);
    provider = AnalyzerProvider();
    // 40 words with a page small enough that several pages exist. The
    // page size has to go through appState, because the screen pushes
    // appState's persisted values back into the provider on every build.
    appState.setAnalysisPageLines(10);
    appState.setAnalysisPageChars(0);
    provider.testSetAnalyzedWords(
      List.generate(40, (i) => AnalyzedWord(word: 'w$i')),
    );
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: ChangeNotifierProvider<SRSService>.value(
          value: srs,
          child: ChangeNotifierProvider<AnalyzerProvider>.value(
            value: provider,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: AppLocalizations.supportedLocales,
              home: const AnalyzeScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the analysis starts on the first page', (tester) async {
    await pumpScreen(tester);
    expect(provider.currentPage, 0);
    expect(provider.totalPages, greaterThan(1));
  });

  testWidgets('scrolling to the bottom advances the page', (tester) async {
    await pumpScreen(tester);
    final before = provider.currentPage;

    // Flings punch the scroll controller to the bottom the way a fast
    // wheel flick does, which is what the handler is for.
    final listFinder = find.byType(CustomScrollView);
    await tester.fling(listFinder, const Offset(0, -4000), 1200);
    await tester.pumpAndSettle();

    expect(
      provider.currentPage,
      greaterThan(before),
      reason: 'reaching the bottom must turn the page on its own',
    );
  });

  testWidgets('one reach of the bottom advances exactly one page', (
    tester,
  ) async {
    await pumpScreen(tester);
    final listFinder = find.byType(CustomScrollView);
    await tester.fling(listFinder, const Offset(0, -4000), 1200);
    await tester.pumpAndSettle();
    final advancedTo = provider.currentPage;

    // Still parked at the bottom: a settle without new scrolling must
    // not keep firing.
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    expect(provider.currentPage, advancedTo);
  });

  testWidgets('the last page does not run past the end', (tester) async {
    await pumpScreen(tester);
    provider.lastPage();
    await tester.pumpAndSettle();
    final last = provider.totalPages - 1;
    expect(provider.currentPage, last);

    final listFinder = find.byType(CustomScrollView);
    await tester.fling(listFinder, const Offset(0, -4000), 1200);
    await tester.pumpAndSettle();
    expect(provider.currentPage, last);
  });
}
