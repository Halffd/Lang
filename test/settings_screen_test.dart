// Tests for the settings screen.
//
// The screen used to render as a blank window: its cloud-sync section
// probed the Supabase client, which only exists when the app was built
// with Supabase credentials. Without them the probe threw a
// LateInitializationError and took the whole screen down.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/storage_service.dart';
import 'package:lang/core/services/supabase_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/user_profile_provider.dart';
import 'package:lang/presentation/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<AppState> pumpSettings(WidgetTester tester) async {
    final state = AppState(StorageService());
    await state.storageService.init();
    final profile = UserProfileProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: state),
          ChangeNotifierProvider<UserProfileProvider>.value(value: profile),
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
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return state;
  }

  test('the supabase service reports unconfigured instead of throwing', () {
    // the app ships without Supabase credentials: asking whether it is
    // configured must not throw
    final service = SupabaseService();
    expect(service.isConfigured, isFalse);
    expect(service.isInitialized, isFalse);
    expect(service.currentUserId, isNull);
  });

  test('cloud status never throws on short or missing user IDs', () {
    // The status row used to call substring(0, 8) directly, which threw
    // RangeError for malformed IDs and blanked the whole Settings screen.
    expect(formatShortUserId(null), 'unknown');
    expect(formatShortUserId(''), 'unknown');
    expect(formatShortUserId('abc'), 'abc');
    expect(formatShortUserId('12345678'), '12345678');
    expect(formatShortUserId('1234567890'), '12345678…');
  });

  testWidgets('the settings screen renders without Supabase configured', (
    tester,
  ) async {
    await pumpSettings(tester);

    // the app bar and the first section must be there: a blank window
    // means the build threw
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Backup & Sync'), findsOneWidget);
  });

  testWidgets('the settings screen lists its sections', (tester) async {
    await pumpSettings(tester);

    // the sections live further down the list: scroll each one into
    // view instead of guessing how far a drag goes. The settings
    // content has its own scrollable (the sidebar is the first one).
    await tester.scrollUntilVisible(
      find.text('Live OCR'),
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('settingsContentScroll')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
            ),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Live OCR'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Global hotkeys'),
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('settingsContentScroll')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
            ),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Global hotkeys'), findsOneWidget);
  });

  testWidgets('the settings sidebar lists the section tree', (tester) async {
    await pumpSettings(tester);

    // the sidebar names the sections, grouped
    expect(find.text('Find a setting'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Storage and backup'), findsOneWidget);
    expect(find.text('Popup and Yomitan settings'), findsOneWidget);
    expect(find.text('Dictionaries'), findsOneWidget);
  });

  testWidgets('the sidebar filter narrows the tree', (tester) async {
    await pumpSettings(tester);

    // before filtering: several sections listed
    expect(find.text('Search'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'dictionar');
    await tester.pump();

    // the filter keeps the matching group and drops the rest
    expect(find.text('Dictionaries'), findsOneWidget);
    expect(find.text('Manage and import/export'), findsOneWidget);
    expect(find.text('Storage and backup'), findsNothing);
  });

  testWidgets('choosing a section marks it selected in the sidebar', (
    tester,
  ) async {
    await pumpSettings(tester);

    final item = find.text('Global hotkeys');
    await tester.tap(item);
    await tester.pump(const Duration(milliseconds: 400));

    // the chosen entry stays highlighted in the tree
    final tile = tester.widget<ListTile>(
      find.ancestor(of: item, matching: find.byType(ListTile)),
    );
    expect(tile.selected, isTrue);
  });
}
