// The popup card must stay interactive: clicking its body, selecting its
// text and right-clicking it all reach the content, while a click outside
// still dismisses. The scrim used to be a full-screen catcher over the card.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/popup_dictionary_controller.dart'
    show PopupCard;

void main() {
  testWidgets('a tap inside the card reaches the body, not the scrim', (
    tester,
  ) async {
    var bodyTaps = 0;
    var dismissed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 200,
            height: 400,
            child: PopupCardTestHarness(
              onBodyTap: () => bodyTaps++,
              onDismiss: () => dismissed++,
            ),
          ),
        ),
      ),
    );

    // The card sits at the top-left of the harness box; its body is a
    // button the harness puts there.
    final body = find.text('popup body');
    expect(body, findsOneWidget);

    await tester.tap(body);
    await tester.pumpAndSettle();

    expect(bodyTaps, 1);
    expect(dismissed, 0);
  });

  testWidgets('a tap below the card dismisses the popup', (tester) async {
    var dismissed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 500,
            child: PopupCardTestHarness(onDismiss: () => dismissed++),
          ),
        ),
      ),
    );

    // Below the visible card (its body ends ~120px from the top of the
    // 500px harness box), so this lands on the dismiss scrim.
    final bodyRect = tester.getRect(find.text('popup body'));
    final target = Offset(bodyRect.center.dx, bodyRect.bottom + 60);
    expect(bodyRect.bottom, lessThan(target.dy));
    await tester.tapAt(target);
    await tester.pumpAndSettle();

    expect(dismissed, 1);
  });

  testWidgets('the card body accepts a secondary (right) click', (
    tester,
  ) async {
    var dismissed = 0;
    final menuCalls = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 200,
            height: 400,
            child: PopupCardTestHarness(
              onDismiss: () => dismissed++,
              onContextMenu: (term) => menuCalls.add(term),
            ),
          ),
        ),
      ),
    );

    // A right-press on the card's own text must not dismiss, and the
    // body's own context menu must open.
    //
    // Both the down and the up land on the body: a tap recognizer needs
    // a matched pair at the same target, so a down outside the body
    // (the old offset pair) never completes a tap and the assertion
    // proves nothing about the card.
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.down(tester.getCenter(find.text('popup body')));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dismissed, 0);
    // The harness's body reports the secondary tap, so the assertion is
    // the proof that the right-click reached the body: without it this
    // test only showed the scrim did not eat the press.
    expect(menuCalls, contains('食べる'));
  });
}

/// Renders [PopupDictionaryController.PopupCard] through the same overlay
/// path the controller uses, in a box small enough that the scrim's
/// carve-out is exercised.
class PopupCardTestHarness extends StatelessWidget {
  const PopupCardTestHarness({
    super.key,
    required this.onDismiss,
    this.onBodyTap,
    this.onContextMenu,
  });

  final VoidCallback onDismiss;
  final VoidCallback? onBodyTap;
  final ValueChanged<String>? onContextMenu;

  @override
  Widget build(BuildContext context) {
    return Overlay(
      initialEntries: [
        OverlayEntry(
          builder: (_) => PopupCard(
            body: GestureDetector(
              onTap: onBodyTap,
              onSecondaryTap: onContextMenu == null
                  ? null
                  : () => onContextMenu!('食べる'),
              child: const Text('popup body'),
            ),
            onDismiss: onDismiss,
            width: 160,
            maxHeight: 100,
          ),
        ),
      ],
    );
  }
}
