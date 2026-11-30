// The Anki export dialog's deck/profile/note-type picks: detection
// failures are shown, and one sheet changes all three.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/storage_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/widgets/anki_export_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final word = AnalyzedWord(word: '読む', reading: 'よむ', sentence: '本を読む。');

  /// Open the export dialog on top of a provider stack.
  ///
  /// No Anki listens in tests, so every AnkiConnect call fails: that is
  /// exactly the case the dialog used to swallow.
  Future<(WidgetTester, AppState)> pumpDialog(
    WidgetTester tester, {
    List<String> decks = const ['Default'],
  }) async {
    tester.view.physicalSize = const Size(1400, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = StorageService();
    await storage.init();
    final appState = AppState(storage);
    appState.setAnkiDecks(decks);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AnalyzerProvider>.value(
            value: AnalyzerProvider(),
          ),
          ChangeNotifierProvider<AppState>.value(value: appState),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAnkiExportDialog(
                  context,
                  context.read<AnalyzerProvider>(),
                  word,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return (tester, appState);
  }

  testWidgets('the deck row offers a quick-change button', (tester) async {
    await pumpDialog(tester);

    expect(find.byIcon(Icons.swap_horiz), findsOneWidget);
    expect(
      find.byTooltip('Quick change deck, profile or note type'),
      findsOneWidget,
    );
  });

  testWidgets('a failed detection is reported, not swallowed', (tester) async {
    // The regression: the empty catch left the deck list at its
    // hardcoded 'Default' with no indication that detection had failed.
    await pumpDialog(tester);

    await tester.tap(find.byIcon(Icons.swap_horiz));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // the sheet opened, with the reason in it
    expect(find.text('Quick change'), findsOneWidget);
    // the reason shows in the sheet and in the dialog's deck row
    expect(find.textContaining('HTTP 400'), findsNWidgets(2));
  });

  testWidgets('picking a deck updates the app setting', (tester) async {
    // The deck picker here and the one in settings used to be two
    // separate states: changing it here left settings showing the old
    // deck.
    final (_, appState) = await pumpDialog(
      tester,
      decks: ['Mining', 'Core 2k'],
    );

    // the deck dropdown is the last of the two (note type comes first)
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Mining').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(appState.currentAnkiDeck, 'Mining');
  });
}