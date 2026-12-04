import 'dart:convert';

/// One dictionary in a collection: the metadata Yomitan keeps about an
/// installed dictionary.
class CollectionDictionary {
  final String title;
  final String? revision;
  final int? version;
  final int? termCount;
  final int? kanjiCount;
  final bool enabled;
  final int priority;

  const CollectionDictionary({
    required this.title,
    this.revision,
    this.version,
    this.termCount,
    this.kanjiCount,
    this.enabled = true,
    this.priority = 0,
  });

  Map<String, dynamic> toYomitanRow() => {
    'title': title,
    if (revision != null) 'revision': revision,
    'sequenced': true,
    'version': version ?? 3,
    'importDate': DateTime.now().millisecondsSinceEpoch,
    'prefixWildcardsSupported': false,
    'counts': {
      'terms': {'total': termCount ?? 0},
      'kanji': {'total': kanjiCount ?? 0},
    },
  };
}

/// A Yomitan dictionary collection parsed from (or written in) the
/// dexie export format.
class DictionaryCollection {
  final List<CollectionDictionary> dictionaries;

  const DictionaryCollection(this.dictionaries);

  bool get isEmpty => dictionaries.isEmpty;

  int get totalTerms =>
      dictionaries.fold(0, (sum, d) => sum + (d.termCount ?? 0));
}

/// Reads and writes Yomitan's dictionary-collection format.
///
/// The file Yomitan exports (`yomitan-dictionaries-*.json`) is a
/// [dexie](https://dexie.org) database dump: `{formatName: 'dexie',
/// data: {tables: [...], data: [{tableName: 'dictionaries', rows:
/// [...]}, ...]}}`. Only the `dictionaries` table carries the
/// collection metadata; the `terms`/`kanji` tables are the full
/// dictionary data (gigabytes), which a collection import does not
/// need — the app keeps its terms in its own SQLite database.
///
/// Recognising this format is what lets a user move their dictionary
/// list between Yomitan and this app instead of re-picking every
/// dictionary by hand.
class YomitanDictionaryCollectionService {
  const YomitanDictionaryCollectionService._();

  /// Parse a dexie export. Returns null when [raw] is not a dexie
  /// dump (no `formatName: "dexie"` header).
  static DictionaryCollection? parse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['formatName'] != 'dexie') return null;
      final data = decoded['data'];
      if (data is! Map<String, dynamic>) return null;
      final tables = data['data'];
      if (tables is! List) return null;
      for (final table in tables) {
        if (table is! Map<String, dynamic>) continue;
        if (table['tableName'] != 'dictionaries') continue;
        final rows = table['rows'];
        if (rows is! List) return null;
        return DictionaryCollection([
          for (final row in rows)
            if (row is Map<String, dynamic>)
              _rowToDictionary(_unwrapDexieRow(row)),
        ]);
      }
      // a dexie dump without a dictionaries table is an empty
      // collection, not an error
      return const DictionaryCollection([]);
    } catch (_) {
      return null;
    }
  }

  /// Write the app's dictionary list as a dexie export Yomitan can
  /// read.
  static String export(DictionaryCollection collection) {
    final rows = [
      for (final d in collection.dictionaries) d.toYomitanRow(),
    ];
    final dump = <String, dynamic>{
      'formatName': 'dexie',
      'formatVersion': 1,
      'data': {
        'databaseName': 'dict',
        'databaseVersion': 6,
        'tables': [
          {
            'name': 'dictionaries',
            'schema': '++,title,version',
            'rowCount': rows.length,
          },
        ],
        'data': [
          {'tableName': 'dictionaries', 'inbound': false, 'rows': rows},
        ],
      },
    };
    return jsonEncode(dump);
  }

  /// Dexie writes a row as `{"$":[id, object], "$types": {...}}`: the
  /// real dictionary metadata sits in the second element. Rows that are
  /// already flat objects pass through unchanged.
  static Map<String, dynamic> _unwrapDexieRow(Map<String, dynamic> row) {
    final wrapped = row[r'$'];
    if (wrapped is List && wrapped.isNotEmpty) {
      final candidate = wrapped.length > 1 ? wrapped[1] : wrapped[0];
      if (candidate is Map<String, dynamic>) return candidate;
    }
    return row;
  }

  static CollectionDictionary _rowToDictionary(Map<String, dynamic> row) {
    final counts = row['counts'];
    int? terms;
    int? kanji;
    if (counts is Map<String, dynamic>) {
      final t = counts['terms'];
      if (t is Map && t['total'] is int) terms = t['total'] as int;
      final k = counts['kanji'];
      if (k is Map && k['total'] is int) kanji = k['total'] as int;
    }
    final version = row['version'];
    return CollectionDictionary(
      title: row['title']?.toString() ?? '',
      revision: row['revision']?.toString(),
      version: version is int ? version : null,
      termCount: terms,
      kanjiCount: kanji,
      enabled: row['enabled'] is bool ? row['enabled'] as bool : true,
    );
  }
}