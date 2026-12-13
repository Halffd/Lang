// Navigating away from a screen and back must not destroy its State.
//
// Caching the widget instance does not achieve this: a widget left out
// of the tree is disposed, so caching only avoided rebuilding a widget
// that was already gone. The Speech↔Analysis round trip lost a live
// recording and the session's segments, and switching screens took
// seconds because every switch rebuilt each screen from scratch.
//
// These tests pin the contract the shell now implements: an opened
// screen stays mounted while the user is elsewhere.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/nav_destinations.dart';

import 'split_pane_test.dart' show pumpShell;

/// Taps the bottom-bar tile that shows [label].
Future<void> tapDestination(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(Tooltip, label));
  await tester.pumpAndSettle();
}

/// Localized label of destination [index], as the bottom bar renders it.
String labelOf(int index) =>
    navDestinations[index].resolveLabel(AppLocalizationsEn());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('shell keeps visited screens mounted', () {
    testWidgets('a screen keeps its State across navigation away and back', (
      tester,
    ) async {
      await pumpShell(tester);

      // First destination: interact with it so it holds State. The dict
      // screen keeps a text field, which is the realistic case — typed
      // text used to vanish on return.
      final first = labelOf(0);
      final second = labelOf(1);

      final field = find.byType(TextField).first;
      await tester.enterText(field, '日本語');
      await tester.pumpAndSettle();

      await tapDestination(tester, second);
      await tapDestination(tester, first);

      // The text survived, so the screen's State was never disposed.
      expect(tester.widget<TextField>(field).controller?.text, '日本語');
    });

    testWidgets('the previous screen is offstage, not laid out', (
      tester,
    ) async {
      await pumpShell(tester);

      await tapDestination(tester, labelOf(1));

      // Hidden screens stay in the tree (that is what keeps State alive)
      // but must not occupy space, so the visible one gets the full body.
      final hidden = tester.widgetList<Offstage>(find.byType(Offstage));
      expect(hidden, isNotEmpty);
      for (final widget in hidden) {
        expect(widget.offstage, isTrue);
      }
    });

    testWidgets('a route is kept alive only after it has been opened', (
      tester,
    ) async {
      await pumpShell(tester);

      // A never-opened route has no State to preserve, so the shell
      // builds exactly one screen: the visible one plus no keep-alives.
      expect(tester.widgetList<Offstage>(find.byType(Offstage)), isEmpty);

      // Open the writer, then leave it: the route stays mounted.
      await tapDestination(tester, labelOf(7));
      await tapDestination(tester, labelOf(0));
      expect(tester.widgetList<Offstage>(find.byType(Offstage)), isNotEmpty);
    });
  });
}
