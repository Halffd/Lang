import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:lang/domain/entities/ai_message.dart';
import 'package:lang/domain/repositories/ai_repository.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/presentation/screens/ai_screen.dart';

const _onePixelPng = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  6,
  0,
  0,
  0,
  31,
  21,
  196,
  137,
  0,
  0,
  0,
  13,
  73,
  68,
  65,
  84,
  8,
  215,
  99,
  248,
  207,
  192,
  240,
  31,
  0,
  5,
  0,
  1,
  255,
  137,
  153,
  61,
  29,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];

void main() {
  late _RecordingAiRepository repository;
  late AiProvider provider;

  setUp(() {
    repository = _RecordingAiRepository();
    provider = AiProvider(repository);
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AiProvider>.value(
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
          home: const AiScreen(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('AI quick actions are visible', (tester) async {
    await pumpScreen(tester);

    for (final label in [
      'Word image',
      'Learning',
      'Grammar help',
      'Translate',
      'Google Images',
      'Google Search',
    ]) {
      expect(
        find.widgetWithText(ActionChip, label),
        findsOneWidget,
        reason: label,
      );
    }
  });

  testWidgets('word image action builds a flashcard prompt', (tester) async {
    await pumpScreen(tester);
    await tester.enterText(find.byType(TextField), '猫');
    await tester.tap(find.widgetWithText(ActionChip, 'Word image'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(repository.imagePrompts, hasLength(1));
    expect(repository.imagePrompts.single, contains('猫'));
    expect(repository.imagePrompts.single, contains('flashcard illustration'));
  });

  testWidgets('grammar and learning actions send learning prompts', (
    tester,
  ) async {
    await pumpScreen(tester);

    await tester.enterText(find.byType(TextField), '猫は寝る');
    await tester.tap(find.widgetWithText(ActionChip, 'Grammar help'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(repository.textPrompts, hasLength(1));
    expect(repository.textPrompts.single, contains('Analyze the grammar'));
    expect(repository.textPrompts.single, contains('猫は寝る'));

    await tester.enterText(find.byType(TextField), '日本語');
    await tester.tap(find.widgetWithText(ActionChip, 'Learning'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(repository.textPrompts, hasLength(2));
    expect(repository.textPrompts.last, contains('beginner-friendly lesson'));
    expect(repository.textPrompts.last, contains('日本語'));
  });

  testWidgets('translate uses the selected target language', (tester) async {
    await pumpScreen(tester);
    final languageDropdown = find.ancestor(
      of: find.text('English'),
      matching: find.byType(DropdownButton<String>),
    );
    await tester.tap(languageDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Japanese').last);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '猫');
    await tester.tap(find.widgetWithText(ActionChip, 'Translate'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(repository.translations, hasLength(1));
    expect(repository.translations.single.$1, '猫');
    expect(repository.translations.single.$2, 'Japanese');
  });

  testWidgets('search actions require input', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.widgetWithText(ActionChip, 'Google Search'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Type a word or sentence first.'), findsOneWidget);
    expect(repository.textPrompts, isEmpty);
  });
}

class _RecordingAiRepository implements AiRepository {
  final List<String> textPrompts = [];
  final List<String> imagePrompts = [];
  final List<(String, String)> translations = [];

  @override
  Future<String> generateText(
    String prompt,
    String provider, {
    String? apiKey,
    Map<String, dynamic>? responseSchema,
  }) async {
    textPrompts.add(prompt);
    return 'ok';
  }

  @override
  Future<String> generateImage(
    String prompt, {
    String? negativePrompt,
    String? apiKey,
  }) async {
    imagePrompts.add(prompt);
    return base64Encode(Uint8List.fromList(_onePixelPng));
  }

  @override
  Future<String> translate(
    String text,
    String targetLang, {
    String? apiKey,
  }) async {
    translations.add((text, targetLang));
    return 'translated';
  }

  @override
  Future<String> summarize(String text, {String? apiKey}) async => 'summary';

  @override
  Future<List<Map<String, String>>> breakdown(
    String text, {
    String? apiKey,
  }) async => const [];

  @override
  Future<String> extractTextFromImage(
    String imageBase64, {
    String? prompt,
    String? apiKey,
  }) async => 'text';

  @override
  Future<List<Map<String, String>>> getCustomPrompts() async => const [];

  @override
  Future<void> saveCustomPrompt(String name, String prompt) async {}

  @override
  Future<void> deleteCustomPrompt(String name) async {}

  @override
  Future<void> saveMessage(AiMessage message) async {}

  @override
  Future<List<AiMessage>> getHistory() async => const [];

  @override
  Future<void> clearHistory() async {}
}
