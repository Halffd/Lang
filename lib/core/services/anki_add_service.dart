import 'package:flutter/foundation.dart';

import 'package:lang/data/services/anki_connect_service.dart';

/// What happened when a card was added.
enum AnkiAddOutcome { added, duplicate, failed }

/// The result of one add, with the detail a UI needs.
class AnkiAddResult {
  const AnkiAddResult.added(int id)
    : outcome = AnkiAddOutcome.added,
      noteId = id,
      error = null;

  const AnkiAddResult.duplicate()
    : outcome = AnkiAddOutcome.duplicate,
      noteId = null,
      error = null;

  const AnkiAddResult.failed(String message)
    : outcome = AnkiAddOutcome.failed,
      noteId = null,
      error = message;

  final AnkiAddOutcome outcome;

  /// The note id Anki assigned, when [outcome] is [AnkiAddOutcome.added].
  final int? noteId;
  final String? error;

  bool get isAdded => outcome == AnkiAddOutcome.added;
  bool get isDuplicate => outcome == AnkiAddOutcome.duplicate;
  bool get isFailure => outcome == AnkiAddOutcome.failed;

  /// The message to show the user. Never claims success for a failure.
  String get message => switch (outcome) {
    AnkiAddOutcome.added => 'Added to Anki',
    AnkiAddOutcome.duplicate => 'Already in Anki',
    AnkiAddOutcome.failed => error ?? 'Could not add to Anki',
  };
}

/// What to put on the note, in the app's own vocabulary.
class AnkiNoteRequest {
  const AnkiNoteRequest({
    required this.term,
    this.reading = '',
    this.definition = '',
    this.sentence = '',
    this.deckName,
    this.modelName,
    this.tags = const [],
  });

  final String term;
  final String reading;
  final String definition;
  final String sentence;

  /// Deck to add to; null takes the user's configured deck.
  final String? deckName;

  /// Note type; null takes the user's configured note type.
  final String? modelName;
  final List<String> tags;
}

/// One reliable way to add a card to Anki, for every caller.
///
/// The app had three independent Anki "add" call sites, and two of them
/// (the dictionary card and the popup dictionary) reported success
/// whenever no exception was thrown. AnkiConnect answers a duplicate
/// with a null result rather than an error, so those paths claimed a
/// card was added when nothing was — and none of them used the user's
/// configured deck or note type, hardcoding 'Basic' and a fixed deck.
///
/// This service resolves the configuration, verifies the result, and
/// distinguishes added / duplicate / failed so the UI can tell the
/// truth. It also opens the Anki browser on the new note, which every
/// entry point wants and none had.
class AnkiAddService {
  AnkiAddService({AnkiConnectService? service})
    : _anki = service ?? AnkiConnectService();

  final AnkiConnectService _anki;

  /// The deck a new card goes to when the caller does not name one.
  static const String fallbackDeck = 'Default';

  /// The note type a new card uses when the caller does not name one.
  static const String fallbackModel = 'Basic';

  /// Add [request] to Anki.
  ///
  /// Verifies the outcome instead of assuming: AnkiConnect returns null
  /// both for a duplicate note and for a refused permission request, so
  /// a second call to [AnkiConnectService.canAddNote] tells those apart
  /// from a real failure — nothing is reported as added until Anki has
  /// assigned a note id.
  Future<AnkiAddResult> add(AnkiNoteRequest request) async {
    final term = request.term.trim();
    if (term.isEmpty) {
      return const AnkiAddResult.failed('No word to add');
    }
    final deck = _deck(request);
    final model = _model(request);
    final fields = await _fields(request, model);
    try {
      final noteId = await _anki.addNote(
        deckName: deck,
        modelName: model,
        fields: fields,
        tags: request.tags,
      );
      if (noteId != null) return AnkiAddResult.added(noteId);

      // Null is ambiguous: duplicate, or Anki refused the add. Ask
      // whether it could add a note it already has.
      try {
        final can = await _anki.canAddNote(deck, model, fields);
        if (can) {
          // Anki would allow it, so the null was something else — treat
          // it as a failure rather than claiming success.
          return const AnkiAddResult.failed(
            'Anki did not confirm the note was added',
          );
        }
        return const AnkiAddResult.duplicate();
      } on AnkiConnectException catch (e) {
        // canAddNote collapses transport/API errors to `false`, which
        // would report a real failure as "already in Anki". Surface it
        // as the failure it is.
        return AnkiAddResult.failed(e.message);
      }
    } on AnkiConnectException catch (e) {
      return AnkiAddResult.failed(e.message);
    } catch (e) {
      return AnkiAddResult.failed('$e');
    }
  }

  /// Open the Anki browser filtered to [deck] so the user can inspect
  /// what was just added. Returns false when the call fails.
  Future<bool> openBrowser({required String deck, required int noteId}) async {
    try {
      // guiBrowse takes a search query; "nid:<id>" selects the note, so
      // the browser opens directly on the card that was added.
      await _anki.guiBrowse('nid:$noteId');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Merge the request's fields into Anki's field names for [model].
  ///
  /// A note type with fields the app does not fill is fine (Anki leaves
  /// them empty); the reverse is not — a field Anki does not have makes
  /// the whole add fail, so only recognised fields are sent.
  Future<Map<String, String>> _fields(
    AnkiNoteRequest request,
    String model,
  ) async {
    final values = <String, String>{
      if (request.term.isNotEmpty) 'Front': request.term,
      if (request.reading.isNotEmpty) 'Reading': request.reading,
      if (request.definition.isNotEmpty) 'Back': request.definition,
      if (request.sentence.isNotEmpty) 'Sentence': request.sentence,
    };
    // Only keep the fields the note type actually defines. Asking Anki
    // for the model's fields costs one request per add, and a wrong
    // field name fails the whole note — including on the Basic fallback,
    // which has none of Reading/Sentence.
    try {
      final available = (await _anki.getModelFieldNames(model)).keys.toSet();
      if (available.isEmpty) return values;
      return {
        for (final entry in values.entries)
          if (available.contains(entry.key)) entry.key: entry.value,
      };
    } catch (_) {
      // A missing/renamed note type must not lose the card's term: send
      // everything we know and let Anki's own validation decide.
      return values;
    }
  }

  /// The deck to add to: the caller's, else the configured one.
  String _deck(AnkiNoteRequest request) {
    final named = request.deckName?.trim();
    if (named != null && named.isNotEmpty) return named;
    return _configuredDeck.isNotEmpty ? _configuredDeck : fallbackDeck;
  }

  /// The note type to use: the caller's, else the configured one.
  String _model(AnkiNoteRequest request) {
    final named = request.modelName?.trim();
    if (named != null && named.isNotEmpty) return named;
    return _configuredModel.isNotEmpty ? _configuredModel : fallbackModel;
  }

  // The configured deck and note type are set from the settings screen
  // (app_state: ankiDecks / currentAnkiDeck / ankiConnectModel), read
  // through [configure] so no provider import is needed here.
  String _configuredDeck = '';
  String _configuredModel = '';

  /// Point the service at the user's Anki settings.
  void configure({String? deck, String? model}) {
    _configuredDeck = deck?.trim() ?? _configuredDeck;
    _configuredModel = model?.trim() ?? _configuredModel;
  }

  /// The deck most recently configured, for the "Open in Anki" action.
  String get effectiveDeck =>
      _configuredDeck.isNotEmpty ? _configuredDeck : fallbackDeck;

  @visibleForTesting
  String get configuredDeck => _configuredDeck;
  @visibleForTesting
  String get configuredModel => _configuredModel;
}
