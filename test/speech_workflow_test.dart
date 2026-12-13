import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/history_service.dart';
import 'package:lang/core/services/speech_service.dart';
import 'package:lang/core/services/storage_service.dart';
import 'package:lang/core/services/word_card_generator.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/domain/entities/translation_model.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/screens/speech_tab.dart';
import 'package:lang/presentation/widgets/annotated_line.dart';

class _MemorySessionsFile extends Fake implements File {
  String? contents;

  @override
  bool existsSync() => contents != null;

  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    final value = contents;
    if (value == null) {
      throw const FileSystemException('No saved sessions', 'memory');
    }
    return value;
  }

  @override
  Future<File> writeAsString(
    String value, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    contents = value;
    return this;
  }
}

class _BlockingCardGenerator extends WordCardGenerator {
  final calls = <String>[];
  final pending = <Completer<WordCardResult>>[];
  bool generating = false;
  int completed = 0;

  @override
  bool get isGenerating => generating;

  @override
  Future<WordCardResult> generate(
    String text,
    String language, {
    String wiktionaryOverride = 'auto',
  }) {
    calls.add(text);
    generating = true;
    final completer = Completer<WordCardResult>();
    pending.add(completer);
    return completer.future.whenComplete(() => generating = false);
  }

  void completeNext() {
    final card = AnalyzedWord(word: calls[completed++]);
    pending
        .removeAt(0)
        .complete(
          WordCardResult(cards: [card], newCards: [card], texts: [card.word]),
        );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _MemorySessionsFile sessionsFile;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    HistoryService.instance.resetForTest();
    tempDir = await Directory.systemTemp.createTemp('speech_workflow_test');
    sessionsFile = _MemorySessionsFile();
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  Future<SpeechTabState> pumpSpeech(
    WidgetTester tester, {
    void Function(AppState appState)? configure,
    WordCardGenerator? cardGenerator,
    SpeechTranslationHandler? translationHandler,
    Size size = const Size(1200, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = StorageService();
    await storage.init();
    final appState = AppState(storage);
    appState.setSpeechAutoCards(false);
    configure?.call(appState);
    final service = SpeechService();
    service.modelsDirProvider = () async => tempDir;
    service.runCommand = (executable, arguments) async => (1, '', '');
    service.micProbeOverride = () async => false;
    final key = GlobalKey<SpeechTabState>();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SpeechTab(
              key: key,
              service: service,
              cardGenerator: cardGenerator,
              sessionsFile: sessionsFile,
              translationHandler: translationHandler,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final state = key.currentState!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    return state;
  }

  Map<String, dynamic> savedSessions() {
    return jsonDecode(sessionsFile.readAsStringSync()) as Map<String, dynamic>;
  }

  List<dynamic> autoRows(Map<String, dynamic> sessions, String name) {
    return sessions[name] as List<dynamic>;
  }

  Map<String, dynamic> metadata(List<dynamic> rows) {
    return rows.lastWhere((row) => row is Map && row['sessionMeta'] == true)
        as Map<String, dynamic>;
  }

  SpeechSegment segment(
    String text, {
    String language = 'ja',
    int startMs = 0,
  }) {
    return SpeechSegment(
      text: text,
      language: language,
      startMs: startMs,
      endMs: startMs + 1000,
    );
  }

  testWidgets('filtered side-by-side translations, ruby, and panel resizing', (
    tester,
  ) async {
    late AppState appState;
    final state = await pumpSpeech(
      tester,
      configure: (value) {
        appState = value;
        value.setSpeechSideBySide(true);
        value.setSpeechTextFilter('keep');
      },
      translationHandler: (request) async => 'translated ${request.sourceText}',
    );
    await state.debugAddSegment(segment('keep 犬'), translate: true);
    await state.debugAddSegment(segment('drop 猫'), translate: true);
    await state.debugAddSegment(segment('keep 語'), translate: true);
    state.debugSetCards([AnalyzedWord(word: '犬', reading: 'いぬ')]);
    await tester.pump();

    expect(find.byType(AnnotatedLine), findsNWidgets(2));
    expect(find.text('translated keep 犬'), findsOneWidget);
    expect(find.text('translated drop 猫'), findsNothing);
    expect(find.byKey(const Key('speechThreePanelCards')), findsOneWidget);
    expect(find.byKey(const Key('speechRightCards')), findsNothing);
    expect(find.byKey(const Key('speechInlineCards')), findsNothing);

    final original = find.byKey(const Key('speechOriginalColumn'));
    final translation = find.byKey(const Key('speechTranslationColumn'));
    final cards = find.byKey(const Key('speechThreePanelCards'));
    final primary = find.byKey(const Key('speechPrimaryDivider'));
    final secondary = find.byKey(const Key('speechCardsDivider'));
    final leftBefore = tester.getSize(original).width;
    final translationBefore = tester.getSize(translation).width;
    final cardsBefore = tester.getSize(cards).width;

    await tester.drag(primary, const Offset(80, 0));
    await tester.pump();
    expect(tester.getSize(original).width, closeTo(leftBefore + 60, 0.01));
    expect(
      tester.getSize(translation).width,
      closeTo(translationBefore - 60, 0.01),
    );
    expect(tester.getSize(cards).width, closeTo(cardsBefore, 0.01));

    await tester.drag(secondary, const Offset(80, 0));
    await tester.pump();
    expect(tester.getSize(translation).width, closeTo(translationBefore, 0.01));
    expect(tester.getSize(cards).width, closeTo(cardsBefore - 60, 0.01));

    await tester.tap(primary);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(primary);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getSize(original).width,
      closeTo(tester.getSize(translation).width, 0.01),
    );
    expect(
      tester.getSize(original).width,
      closeTo(tester.getSize(cards).width, 0.01),
    );

    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    expect(find.byKey(const Key('speechRightCards')), findsOneWidget);
    expect(find.byKey(const Key('speechThreePanelCards')), findsNothing);
    await tester.drag(primary, const Offset(80, 0));
    await tester.pump();
    expect(tester.getSize(original).width, isNot(347));
    await tester.tap(primary);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(primary);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getSize(original).width,
      closeTo(tester.getSize(translation).width, 0.01),
    );

    appState.setSpeechSideBySide(false);
    await tester.pump();
    expect(find.byKey(const Key('speechInlineCards')), findsOneWidget);
    expect(find.byKey(const Key('speechRightCards')), findsNothing);
    expect(find.byKey(const Key('speechThreePanelCards')), findsNothing);
  });

  testWidgets('card generation queues segments instead of dropping them', (
    tester,
  ) async {
    final generator = _BlockingCardGenerator();
    final state = await pumpSpeech(
      tester,
      cardGenerator: generator,
      configure: (value) => value.setSpeechAutoCards(true),
    );

    await state.debugAddSegment(segment('one'));
    await state.debugAddSegment(segment('two'));
    await tester.pump();
    expect(generator.calls, ['one']);

    generator.completeNext();
    await tester.pump();
    await tester.pump();
    expect(generator.calls, ['one', 'two']);
    generator.completeNext();
    await tester.pump();
    await tester.pump();

    expect(find.text('one'), findsWidgets);
    expect(find.text('two'), findsWidgets);
    expect(generator.pending, isEmpty);
  });

  testWidgets(
    'autosave versions translations and cards and flushes on dispose',
    (tester) async {
      final translation = Completer<String>();
      final requests = <TranslationRequest>[];
      final state = await pumpSpeech(
        tester,
        configure: (value) {
          value.setSpeechLanguage('auto');
          value.setUseLocalTranslation(true);
        },
        translationHandler: (request) {
          requests.add(request);
          return translation.future;
        },
      );
      final pending = state.debugAddSegment(
        segment('こんにちは', language: 'ja'),
        translate: true,
      );
      await tester.pump(const Duration(seconds: 2));
      await state.debugWaitForAutoSave();
      expect(requests.single.sourceLanguage, 'ja');
      var sessions = savedSessions();
      final autoName = sessions.keys.singleWhere(
        (key) => key.startsWith('auto '),
      );
      expect(autoRows(sessions, autoName).first['translation'], isNull);

      translation.complete('hello');
      await pending;
      await tester.pump(const Duration(seconds: 2));
      await state.debugWaitForAutoSave();
      sessions = savedSessions();
      expect(autoRows(sessions, autoName).first['translation'], 'hello');

      state.debugSetCards([
        AnalyzedWord(word: '犬', reading: 'いぬ', ichiMoeDefinitions: ['dog']),
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await state.debugWaitForAutoSave();
      sessions = savedSessions();
      final cards = metadata(autoRows(sessions, autoName))['cards'] as List;
      expect(cards.single['word'], '犬');
      expect(cards.single['reading'], 'いぬ');
    },
  );

  testWidgets('restore keeps cards and absolute timestamps', (tester) async {
    final generator = _BlockingCardGenerator();
    final wallStart = DateTime(2024, 1, 2, 3, 4, 5).millisecondsSinceEpoch;
    final state = await pumpSpeech(
      tester,
      cardGenerator: generator,
      configure: (value) => value.setSpeechShowTimestamps(true),
    );
    await state.debugAddSegment(
      segment('restored', startMs: 61000),
      wallStartMs: wallStart,
    );
    state.debugSetCards([
      AnalyzedWord(word: '犬', reading: 'いぬ', ichiMoeDefinitions: ['dog']),
    ]);
    await tester.pump(const Duration(seconds: 2));
    await state.debugWaitForAutoSave();
    final name = savedSessions().keys.singleWhere(
      (key) => key.startsWith('auto '),
    );

    await state.debugClearForNewSession();
    await state.debugLoadSession(name);
    await tester.pump();

    expect(find.text('いぬ'), findsOneWidget);
    expect(find.text('dog'), findsOneWidget);
    expect(find.text('00:01:01'), findsOneWidget);
    expect(find.text('03:05'), findsOneWidget);
    expect(generator.calls, isEmpty);
  });

  testWidgets('new session resets autosave identity counters and cards', (
    tester,
  ) async {
    final state = await pumpSpeech(tester);
    state.debugAddSegments(['old'], wallStartMs: 1000);
    state.debugSetCards([AnalyzedWord(word: 'old-card')]);
    await tester.pump(const Duration(seconds: 2));
    await state.debugWaitForAutoSave();
    final oldName = savedSessions().keys.singleWhere(
      (key) => key.startsWith('auto '),
    );

    await state.debugClearForNewSession();
    await tester.pump();
    expect(find.byKey(const Key('speechInlineCards')), findsNothing);
    state.debugAddSegments(['new'], wallStartMs: 2000);
    await tester.pump(const Duration(seconds: 2));
    await state.debugWaitForAutoSave();

    final sessions = savedSessions();
    final autoNames = sessions.keys.where((key) => key.startsWith('auto '));
    expect(autoNames.length, 2);
    final newName = autoNames.singleWhere((name) => name != oldName);
    final newRows = autoRows(sessions, newName);
    expect(newRows.where((row) => row['text'] != null).length, 1);
    expect(newRows.first['text'], 'new');
    expect(metadata(newRows)['wallStartMs'], 2000);
    expect(metadata(newRows)['cards'], isEmpty);
    expect(autoRows(sessions, oldName).first['text'], 'old');
  });

  testWidgets('fullscreen filters shortcuts and preserves scroll intent', (
    tester,
  ) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance;
    messenger.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text']?.toString();
        }
        return null;
      },
    );
    addTearDown(
      () => messenger.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final state = await pumpSpeech(
      tester,
      size: const Size(800, 1000),
      configure: (value) => value.setSpeechTextFilter(r'^line'),
    );
    state.debugAddSegments([
      for (var i = 0; i < 35; i++) 'line $i',
      'hidden latest',
    ]);
    await tester.tap(find.byIcon(Icons.fullscreen));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('hidden latest'), findsNothing);
    final list = find.byKey(const Key('immersiveTranscriptList'));
    final scrollController = tester.widget<ListView>(list).controller!;
    expect(
      scrollController.position.pixels,
      closeTo(scrollController.position.maxScrollExtent, 0.01),
    );
    expect(find.text('line 34'), findsOneWidget);

    await tester.tap(find.byKey(const Key('immersiveCopyButton')));
    await tester.pump();
    expect(copied, contains('line 34'));
    expect(copied, isNot(contains('hidden latest')));

    copied = null;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied, contains('line 34'));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await state.debugWaitForAutoSave();
    expect(
      savedSessions().keys.any((key) => key.startsWith('session ')),
      isTrue,
    );
    ScaffoldMessenger.of(tester.element(list)).clearSnackBars();
    await tester.pump(const Duration(milliseconds: 300));

    state.debugAddSegments(['line 35']);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(
      scrollController.position.pixels,
      closeTo(scrollController.position.maxScrollExtent, 0.01),
    );

    scrollController.position.jumpTo(0);
    await tester.pump();
    final latest = find.byKey(const Key('immersiveJumpToLatestButton'));
    expect(latest, findsOneWidget);
    final buttonRect = tester.getRect(latest);
    final listRect = tester.getRect(list);
    expect(buttonRect.right, greaterThan(listRect.center.dx));
    expect(buttonRect.bottom, lessThanOrEqualTo(listRect.bottom));

    state.debugAddSegments(['line 36']);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(scrollController.position.pixels, 0);
    expect(latest, findsOneWidget);

    await tester.tap(latest);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      scrollController.position.pixels,
      closeTo(scrollController.position.maxScrollExtent, 0.01),
    );
    await tester.tap(find.byTooltip('Exit fullscreen'));
    await tester.pump(const Duration(milliseconds: 400));
  });
}
