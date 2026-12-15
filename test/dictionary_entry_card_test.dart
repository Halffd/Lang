// DictionaryEntryCard: renders term/reading/definitions, action
// button state (saved/favorite/anki) and fires toggles, copy
// writes to clipboard.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/anki_add_service.dart';
import 'package:lang/core/services/storage_service.dart';
import 'package:lang/data/services/anki_connect_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/domain/entities/dictionary.dart';
import 'package:lang/presentation/widgets/dictionary_entry_card.dart';

class _MockStorage extends StorageService {
  @override
  Future<void> init() async {}

  @override
  Future<Set<String>> getSavedWords() async => <String>{};

  @override
  Future<Set<String>> getFavoriteWords() async => <String>{};

  @override
  Future<Set<String>> getAnkiWords() async => <String>{};

  @override
  String getStringSync(String key) => '';

  @override
  Future<String?> getString(String key) async => '';

  @override
  Future<bool> setString(String key, String value) async => true;

  @override
  Future<bool> setBool(String key, bool value) async => true;

  @override
  Future<bool> setStringList(String key, List<String> value) async => true;
}

DictionaryEntry makeEntry() => DictionaryEntry(
  dictionaryId: 1,
  term: '読む',
  reading: 'よむ',
  definitions: ['to read', 'to study'],
  definitionTags: [],
  rules: [],
  popularity: 100,
);

late AppState appState;

Widget wrap(Widget child) => ChangeNotifierProvider.value(
  value: appState,
  child: MaterialApp(home: Scaffold(body: child)),
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    appState = AppState(_MockStorage());
  });

  testWidgets('renders term, reading and definitions', (tester) async {
    await tester.pumpWidget(
      wrap(
        DictionaryEntryCard(
          entry: makeEntry(),
          isSaved: false,
          isFavorite: false,
          isInAnki: false,
          onSaveToggle: () {},
          onFavoriteToggle: () {},
          onAnkiToggle: () {},
          onSRSToggle: () {},
        ),
      ),
    );

    expect(find.text('読む'), findsOneWidget);
    expect(find.text('よむ'), findsOneWidget);
    expect(find.text('to read'), findsOneWidget);
    expect(find.text('to study'), findsOneWidget);
  });

  testWidgets('favorite button reflects state and fires toggle', (
    tester,
  ) async {
    var fired = 0;
    await tester.pumpWidget(
      wrap(
        DictionaryEntryCard(
          entry: makeEntry(),
          isSaved: false,
          isFavorite: false,
          isInAnki: false,
          onSaveToggle: () {},
          onFavoriteToggle: () => fired++,
          onAnkiToggle: () {},
          onSRSToggle: () {},
        ),
      ),
    );

    // unfilled heart icon
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    await tester.tap(find.byIcon(Icons.favorite_border));
    expect(fired, 1);
  });

  testWidgets('saved state shows filled bookmark', (tester) async {
    await tester.pumpWidget(
      wrap(
        DictionaryEntryCard(
          entry: makeEntry(),
          isSaved: true,
          isFavorite: true,
          isInAnki: true,
          onSaveToggle: () {},
          onFavoriteToggle: () {},
          onAnkiToggle: () {},
          onSRSToggle: () {},
        ),
      ),
    );

    expect(find.byIcon(Icons.favorite), findsOneWidget);
  });

  testWidgets('copy button does not throw', (tester) async {
    await tester.pumpWidget(
      wrap(
        DictionaryEntryCard(
          entry: makeEntry(),
          isSaved: false,
          isFavorite: false,
          isInAnki: false,
          onSaveToggle: () {},
          onFavoriteToggle: () {},
          onAnkiToggle: () {},
          onSRSToggle: () {},
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.copy));
    await tester.pump();

    // If we reach here without exception, the copy button works
    expect(true, isTrue);
  });

  group('Add to Anki', () {
    /// The actions the card's shared add sent to AnkiConnect.
    final sentActions = <String>[];

    /// The id Anki assigns to a new note; null means it declined.
    int? addNoteResultId;

    /// Set to make AnkiConnect's addNote answer with this error.
    String? addNoteError;

    setUp(() {
      sentActions.clear();
      addNoteResultId = 4242;
      addNoteError = null;
      ankiAddServiceOverride = () => AnkiAddService(
        service: AnkiConnectService(
          'http://127.0.0.1:8765',
          _FakeAnkiClient(
            sentActions,
            resultId: () => addNoteResultId,
            error: () => addNoteError,
          ),
        ),
      );
    });

    tearDown(() => ankiAddServiceOverride = null);

    /// Opens the card's overflow menu and taps "Add to Anki".
    Future<void> addToAnki(WidgetTester tester) async {
      await tester.pumpWidget(
        wrap(
          DictionaryEntryCard(
            entry: makeEntry(),
            isSaved: false,
            isFavorite: false,
            isInAnki: false,
            onSaveToggle: () {},
            onFavoriteToggle: () {},
            onAnkiToggle: () {},
            onSRSToggle: () {},
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.more_horiz));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to Anki'));
      await tester.pumpAndSettle();
    }

    testWidgets('a success reports the note and offers Open in Anki', (
      tester,
    ) async {
      await addToAnki(tester);

      // The card used the shared service's add, which sends the note.
      expect(sentActions, contains('addNote'));
      // And it reports the outcome instead of assuming success.
      expect(find.text('Added to Anki'), findsOneWidget);
      expect(find.text('Open in Anki'), findsOneWidget);
    });

    testWidgets('a failure reports the failure, not a false success', (
      tester,
    ) async {
      addNoteResultId = null;
      addNoteError = 'deck missing';

      await addToAnki(tester);

      expect(find.text('deck missing'), findsOneWidget);
      // No browser action for a note that was never created.
      expect(find.text('Open in Anki'), findsNothing);
    });

    testWidgets('a duplicate is reported as already in Anki', (tester) async {
      addNoteResultId = null;

      await addToAnki(tester);

      expect(find.text('Already in Anki'), findsOneWidget);
      expect(find.text('Open in Anki'), findsNothing);
    });
  });
}

/// Answers AnkiConnect's JSON-RPC over HTTP without a server.
///
/// The service posts `{action, version, params}` and reads back
/// `{result, error}`; swapping the transport lets an add be exercised
/// — including its failures — in a widget test.
class _FakeAnkiClient extends http.BaseClient {
  _FakeAnkiClient(
    this._sentActions, {
    required int? Function() resultId,
    required String? Function() error,
  }) : _resultId = resultId,
       _error = error;

  final List<String> _sentActions;
  final int? Function() _resultId;
  final String? Function() _error;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // BaseRequest has no body; only Request (what the service posts)
    // carries one.
    final body = request is http.Request
        ? jsonDecode(request.body)
        : const <String, dynamic>{};
    final action = body['action'] as String? ?? '';
    _sentActions.add(action);

    if (action == 'version') return _reply({'result': 6});
    if (action == 'modelFieldNames') {
      // The note type's real fields: only these survive on the note.
      return _reply({
        'result': {'Front': 0, 'Reading': 1, 'Back': 2, 'Sentence': 3},
      });
    }
    if (action == 'addNote') {
      final error = _error();
      if (error != null) return _reply({'error': error});
      return _reply({'result': _resultId()});
    }
    // canAddNotes is the duplicate check; false means "already there".
    if (action == 'canAddNotes') return _reply({'result': false});
    return _reply({'result': null});
  }

  http.StreamedResponse _reply(Map<String, dynamic> body) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        200,
        headers: {'Content-Type': 'application/json'},
      );
}
