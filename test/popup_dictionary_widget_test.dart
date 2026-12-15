// Integration: PopupDictionaryScope + controller end-to-end flow.
// Pumps the real scope wrapper, drives pointer events through the
// Listener, and verifies the popup overlay appears, dedupes and
// closes.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/popup_dictionary_controller.dart';
import 'package:lang/domain/entities/popup_dictionary_config.dart';
import 'package:lang/utils/cjk_text_extractor.dart';
import 'package:lang/utils/popup_scan_blocker.dart';
import 'package:lang_core/lang_core.dart' show Token;

/// Deterministic tokenizer for the six-character run used throughout this
/// file. `endIndex` is exclusive, so the three words are [0,3), [3,4)
/// and [4,7) — exactly the segmentation `テスト` needs at offset 4.
Future<List<Token>> _fakeTokenizer(String text) async {
  if (text == '日本語のテスト') {
    return const [
      Token(
        surface: '日本語',
        reading: '',
        definition: '',
        partOfSpeech: 'word',
        startIndex: 0,
        endIndex: 3,
      ),
      Token(
        surface: 'の',
        reading: '',
        definition: '',
        partOfSpeech: 'word',
        startIndex: 3,
        endIndex: 4,
      ),
      Token(
        surface: 'テスト',
        reading: '',
        definition: '',
        partOfSpeech: 'word',
        startIndex: 4,
        endIndex: 7,
      ),
    ];
  }
  // Anything else: one token for the whole run, which is what a
  // tokenizer with no dictionary entries can offer.
  return [
    Token(
      surface: text,
      reading: '',
      definition: '',
      partOfSpeech: 'word',
      startIndex: 0,
      endIndex: text.length,
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PopupDictionaryController controller;

  setUp(() {
    controller = PopupDictionaryController.instance;
    controller.lookupBuilder = (context, lookup) async {
      return Text('popup:${lookup.term}');
    };
    // The real tokenizer awaits DatabaseManager().database, which never
    // resolves in a widget harness — the lookup would hang forever and
    // the popup would never open. A deterministic tokenizer keeps this
    // file a UI test; the real-tokenizer integration test stays separate.
    PopupDictionaryController.tokenizer = _fakeTokenizer;
  });

  tearDown(() {
    controller.lookupBuilder = null;
    controller.config = PopupDictionaryConfig();
    controller.currentRouteName = '';
    controller.hide();
    PopupDictionaryController.resetTokenizer();
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    PopupDictionaryConfig? config,
  }) async {
    controller.config =
        config ??
        PopupDictionaryConfig(
          trigger: PopupTrigger.click,
          scanLength: 16,
          scanDepth: 0,
        );
    controller.currentRouteName = 'analyze';
    await tester.pumpWidget(
      const MaterialApp(
        home: PopupDictionaryScope(
          child: Scaffold(body: Center(child: Text('日本語のテスト'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('click trigger opens popup with extracted term', (tester) async {
    await pumpApp(tester);

    // A tap on the text's centre lands on the particle in the middle of
    // the run, so tap near its top-left instead: that offset is inside
    // the first word, which is what this test is about.
    final runBox = tester.getRect(find.text('日本語のテスト'));
    await tester.tapAt(runBox.topLeft + const Offset(6, 6));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isTrue);
    // A pointer hit on the first word looks that word up, not the run.
    expect(find.text('popup:日本語'), findsOneWidget);
  });

  testWidgets('showLookupFor looks up one word, not the whole run', (
    tester,
  ) async {
    await pumpApp(tester);

    // A sentence handed over with no pointer position: the run's first
    // word is the lookup target, and the sentence stays as context.
    await controller.showLookupFor('日本語のテスト');
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isTrue);
    // 日本語のテスト tokenizes as 日本語 | の | テスト, so the first
    // token's surface is the lookup word — not the whole run, which is
    // the bug this pins.
    expect(find.text('popup:日本語'), findsOneWidget);
    expect(find.text('popup:日本語のテスト'), findsNothing);
  });

  testWidgets('showLookupFor with a hit uses the word under the pointer', (
    tester,
  ) async {
    await pumpApp(tester);

    // の is offset 3, so テスト begins at offset 4 — a hit offset of
    // 3+ must resolve to テスト, which proves the token under the
    // cursor is picked rather than the run's first word.
    const hit = CjkHit(
      term: '日本語のテスト',
      sentence: '日本語のテスト',
      hitOffset: '日本語の'.length,
    );
    await controller.showLookupFor('日本語のテスト', hit: hit);
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isTrue);
    expect(find.text('popup:テスト'), findsOneWidget);
  });

  testWidgets('route gate blocks popup on other screens', (tester) async {
    await pumpApp(
      tester,
      config: PopupDictionaryConfig(
        trigger: PopupTrigger.click,
        allowedScreens: {PopupScreenScope.reader},
      ),
    );

    await tester.tap(find.text('日本語のテスト'));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isFalse);
    expect(find.text('popup:日本語'), findsNothing);
  });

  testWidgets('dismiss catcher closes the popup', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.text('日本語のテスト'));
    await tester.pumpAndSettle();
    expect(controller.isPopupOpen, isTrue);

    // tap the full-screen dismiss catcher (far from the popup card)
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isFalse);
    expect(find.text('popup:日本語'), findsNothing);
  });

  testWidgets('double click trigger needs two clicks', (tester) async {
    await pumpApp(
      tester,
      config: PopupDictionaryConfig(trigger: PopupTrigger.doubleClick),
    );

    // mouse pointer: the double-click trigger only accepts mice.
    // The centre of the run is the particle, so both clicks aim at the
    // first word to keep the looked-up term deterministic.
    final center =
        tester.getRect(find.text('日本語のテスト')).topLeft + const Offset(6, 6);

    // first click: no popup (double-click window is 350ms)
    final g1 = await tester.startGesture(center, kind: PointerDeviceKind.mouse);
    await g1.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.isPopupOpen, isFalse);

    // second click within the window: popup
    final g2 = await tester.startGesture(center, kind: PointerDeviceKind.mouse);
    await g2.up();
    await tester.pumpAndSettle();
    expect(controller.isPopupOpen, isTrue);
    // A pointer hit on the first word looks that word up, not the run.
    expect(find.text('popup:日本語'), findsOneWidget);
  });

  testWidgets('builder returning null keeps popup closed', (tester) async {
    controller.lookupBuilder = (context, lookup) async => null;
    await pumpApp(tester);

    await tester.tap(find.text('日本語のテスト'));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isFalse);
  });

  testWidgets('hide during in-flight lookup does not resurrect popup', (
    tester,
  ) async {
    final completer = Completer<Widget?>();
    controller.lookupBuilder = (context, lookup) => completer.future;

    await pumpApp(tester);
    await tester.tap(find.text('日本語のテスト'));
    await tester.pump(); // lookup now in flight
    expect(controller.isPopupOpen, isFalse);

    // dismiss while lookup is in flight
    controller.hide();
    completer.complete(Text('popup:${'日本語のテスト'}'));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isFalse);
    expect(find.text('popup:日本語のテスト'), findsNothing);
  });

  testWidgets('chrome marked as not-scannable does not open the popup', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: PopupDictionaryScope(
          child: Scaffold(
            body: Column(
              children: [
                PopupScanBlocker(child: Text('分析')),
                Expanded(child: Center(child: Text('日本語のテスト'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.config = PopupDictionaryConfig(
      trigger: PopupTrigger.click,
      scanLength: 16,
      scanDepth: 0,
    );
    controller.currentRouteName = 'analyze';

    await tester.tap(find.text('分析'));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isFalse);
    expect(find.text('popup:分析'), findsNothing);
  });

  testWidgets('scan still works on text outside blocked chrome', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: PopupDictionaryScope(
          child: Scaffold(
            body: Column(
              children: [
                PopupScanBlocker(child: Text('分析')),
                Expanded(child: Center(child: Text('日本語のテスト'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.config = PopupDictionaryConfig(
      trigger: PopupTrigger.click,
      scanLength: 16,
      scanDepth: 0,
    );
    controller.currentRouteName = 'analyze';

    await tester.tap(find.text('日本語のテスト'));
    await tester.pumpAndSettle();

    expect(controller.isPopupOpen, isTrue);
  });
}
