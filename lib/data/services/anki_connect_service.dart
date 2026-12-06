import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

class AnkiConnectException implements Exception {
  final String message;
  AnkiConnectException(this.message);
  @override
  String toString() => message;
}

class AnkiConnectService {
  String url;

  AnkiConnectService([this.url = 'http://127.0.0.1:8765', http.Client? client])
    : _client = client ?? http.Client();

  /// Injectable http client; tests pass a mocking client.
  final http.Client _client;

  Duration timeout = const Duration(seconds: 5);

  Future<dynamic> _call(String action, Map<String, dynamic> params) async {
    try {
      final response = await _client
          .post(
            Uri.parse(url),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'action': action,
              'version': 6,
              'params': params,
            }),
          )
          .timeout(timeout);

      if (response.statusCode != 200) {
        throw AnkiConnectException('HTTP ${response.statusCode}');
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['error'] != null && body['error'] != '') {
        throw AnkiConnectException(body['error'] as String);
      }
      return body['result'];
    } on http.ClientException catch (e) {
      throw AnkiConnectException('Connection failed: ${e.message}');
    } on FormatException {
      throw AnkiConnectException('Invalid response from AnkiConnect');
    } on TimeoutException {
      throw AnkiConnectException(
        'AnkiConnect timed out after ${timeout.inSeconds}s '
        '- is Anki running?',
      );
    }
  }

  /// Unwrap an action's result, rejecting a null one.
  ///
  /// AnkiConnect answers `{"result": null, "error": null}` to an origin
  /// it has no permission for, and to an action the installed add-on
  /// does not implement. Casting that null to a List or Map throws a
  /// bare TypeError, which every caller here swallows: the deck picker
  /// then silently stays on its hardcoded default and the user sees a
  /// "no decks found" screen with no reason. This names the cause.
  static T _requiredResult<T>(String action, dynamic result) {
    if (result == null) {
      throw AnkiConnectException(
        'AnkiConnect returned no result for "$action". Is the '
        'AnkiConnect add-on installed and running? If Anki is asking to '
        'allow a connection, accept it (or run requestPermission).',
      );
    }
    return result as T;
  }

  /// AnkiConnect's own version number.
  ///
  /// This is the probe the add-on documents as the first call a client
  /// should make: a reachable add-on answers a number, and anything
  /// else means the connection itself is the problem.
  Future<int?> version() async {
    final result = await _call('version', {});
    return result is int ? result : null;
  }

  /// Ask Anki to allow API access from this origin.
  ///
  /// AnkiConnect grants permission from an origin the user has
  /// approved, and answers every other action with a null result until
  /// then, so this runs first in any flow that needs to enumerate.
  /// Returns false when Anki does not answer at all.
  Future<bool> requestPermission() async {
    try {
      await _call('requestPermission', {});
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> testConnection() async {
    try {
      await _call('version', {});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The Anki profiles, in the order Anki lists them.
  Future<List<String>> getProfiles() async {
    final result = await _call('getProfiles', {});
    return List<String>.from(_requiredResult('getProfiles', result));
  }

  /// The Anki profile that is currently open.
  Future<String?> getActiveProfile() async {
    final result = await _call('getActiveProfile', {});
    return _requiredResult<String?>('getActiveProfile', result);
  }

  /// Open another Anki profile. Decks and note types are per-profile,
  /// so the pickers are refreshed after this succeeds.
  Future<bool> loadProfile(String name) async {
    try {
      await _call('loadProfile', {'name': name});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Trigger an Anki sync (syncAllCollection is destructive; use 'sync').
  Future<bool> forceSync() async {
    try {
      await _call('sync', {});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Suspend a card by note id. AnkiConnect suspends cards, not
  /// notes, so find the cards for the note first.
  Future<bool> suspendCard(int noteId) async {
    try {
      final cardIds = await _call('findCards', {'query': 'note:$noteId'});
      if (cardIds is List && cardIds.isNotEmpty) {
        await _call('suspend', {'cards': cardIds});
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> getDeckNames() async {
    final result = await _call('deckNames', {});
    return List<String>.from(_requiredResult('deckNames', result));
  }

  Future<Map<String, String>> getDeckNamesAndIds() async {
    final result = await _call('deckNamesAndIds', {});
    final names = _requiredResult<Map<String, dynamic>>(
      'deckNamesAndIds',
      result,
    );
    return names.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<List<String>> getModelNames() async {
    final result = await _call('modelNames', {});
    return List<String>.from(_requiredResult('modelNames', result));
  }

  Future<Map<String, String>> getModelNamesAndIds() async {
    final result = await _call('modelNamesAndIds', {});
    final names = _requiredResult<Map<String, dynamic>>(
      'modelNamesAndIds',
      result,
    );
    return names.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<Map<String, dynamic>> getModelFieldNames(String modelName) async {
    final result = await _call('modelFieldNames', {'modelName': modelName});
    final fields = List<String>.from(
      _requiredResult('modelFieldNames', result),
    );
    return {for (final f in fields) f: ''};
  }

  Future<Map<String, String>> getDeckConfig(String deckName) async {
    final result = await _call('getDeckConfig', {'deck': deckName});
    final config = _requiredResult<Map<String, dynamic>>(
      'getDeckConfig',
      result,
    );
    return config.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String> tags = const [],
    dynamic audio,
    dynamic video,
    dynamic picture,
  }) async {
    final note = <String, dynamic>{
      'deckName': deckName,
      'modelName': modelName,
      'fields': fields,
      'tags': tags,
      'options': {'allowDuplicate': false, 'duplicateScope': 'deck'},
    };

    if (audio != null) note['audio'] = audio;
    if (video != null) note['video'] = video;
    if (picture != null) note['picture'] = picture;

    final result = await _call('addNote', {'note': note});
    return result as int?;
  }

  Future<List<int?>> addNotes(List<Map<String, dynamic>> notes) async {
    final result = await _call('addNotes', {'notes': notes});
    return (result as List).map((e) => e as int?).toList();
  }

  Future<bool> canAddNote(
    String deckName,
    String modelName,
    Map<String, String> fields,
  ) async {
    try {
      final result = await _call('canAddNotes', {
        'notes': [
          {'deckName': deckName, 'modelName': modelName, 'fields': fields},
        ],
      });
      return (result as List).isNotEmpty && result[0] == true;
    } catch (_) {
      return false;
    }
  }

  Future<dynamic> guiAddCards({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String> tags = const [],
  }) async {
    return _call('guiAddCards', {
      'note': {
        'deckName': deckName,
        'modelName': modelName,
        'fields': fields,
        'options': {'allowDuplicate': false, 'duplicateScope': 'deck'},
        'tags': tags,
      },
    });
  }

  /// Open the Anki browser with a search query, so the user can inspect
  /// the note that was just added.
  ///
  /// AnkiConnect's `guiBrowse` takes a plain search string: `nid:<id>`
  /// selects one note, `deck:<name>` a whole deck. Returns normally when
  /// Anki accepts the query; throws when the connection or permission
  /// fails, which is what the caller reports.
  Future<dynamic> guiBrowse(String query) async {
    return _call('guiBrowse', {'query': query});
  }

  Future<List<Map<String, dynamic>>> findCards({
    required String query,
    int limit = 100,
  }) async {
    final cardIds = await _call('findCards', {'query': query});
    if (cardIds == null || (cardIds as List).isEmpty) return [];
    final cardIdsList = List<int>.from(cardIds);
    final info = await _call('cardsInfo', {'cards': cardIdsList});
    return List<Map<String, dynamic>>.from(info as List);
  }
}
