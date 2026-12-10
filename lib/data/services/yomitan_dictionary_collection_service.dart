import 'dart:convert';
import 'dart:io';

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

  /// Parse a dexie export straight off disk.
  ///
  /// Reads only as much of [file] as the `dictionaries` table needs. A
  /// Yomitan export is ~4 GB, and reading it whole into a String —
  /// which the screen used to do — spent seconds and several GB of
  /// heap on data this import never looks at.
  static DictionaryCollection? parseFile(File file) {
    // 1 MB covers the table: 36 rows of metadata, ~19 KB in practice.
    const wanted = 1 << 20;
    try {
      final handle = file.openSync();
      try {
        final text = utf8.decode(
          handle.readSync(wanted),
          // the last chunk may cut a multi-byte character in half; the
          // table never sits on that boundary
          allowMalformed: true,
        );
        final rows = _dictionariesTableRows(text);
        if (rows == null) return null;
        return _collectionFromRows(rows);
      } finally {
        handle.closeSync();
      }
    } catch (_) {
      return null;
    }
  }

  static DictionaryCollection _collectionFromRows(List<dynamic> rows) =>
      DictionaryCollection([
        for (final row in rows)
          if (row is Map<String, dynamic>)
            _rowToDictionary(_unwrapDexieRow(row)),
      ]);

  /// Parse a dexie export. Returns null when [raw] is not a dexie
  /// dump (no `formatName: "dexie"` header).
  ///
  /// The export carries the whole dictionary data after the
  /// `dictionaries` table, which is gigabytes of terms a collection
  /// import does not need — so the table is read out of the text
  /// directly instead of decoding the entire dump. Decoding a 4 GB
  /// Yomitan export is what made this import take minutes and hundreds
  /// of megabytes of heap.
  static DictionaryCollection? parse(String raw) {
    try {
      if (!_isDexieDump(raw)) return null;
      // a dexie dump without a dictionaries table is an empty
      // collection, not an error
      final rows = _dictionariesTableRows(raw) ?? const [];
      return DictionaryCollection([
        for (final row in rows)
          if (row is Map<String, dynamic>)
            _rowToDictionary(_unwrapDexieRow(row)),
      ]);
    } catch (_) {
      return null;
    }
  }

  /// Whether [raw] is a dexie dump at all. A JSON file without the
  /// dexie header is some other file, which is what [parse] rejects.
  static bool _isDexieDump(String raw) {
    if (!raw.trimLeft().startsWith('{')) return false;
    final header = raw.length > 200 ? raw.substring(0, 200) : raw;
    return header.contains('"formatName":"dexie"');
  }

  /// The `dictionaries` table's rows, decoded; null when [raw] is not a
  /// dexie dump.
  ///
  /// Cuts the row array out of the text and decodes only that, so a few
  /// hundred kilobytes are parsed instead of a 4 GB file. The export's
  /// `terms`/`kanji` tables follow this one and are never touched.
  static List<dynamic>? _dictionariesTableRows(String raw) {
    final key = '"tableName"';
    var at = raw.indexOf(key);
    if (at < 0) return null;
    // the value follows the colon and may be surrounded by whitespace
    at = raw.indexOf(':', at);
    if (at < 0) return null;
    if (!raw.substring(at).startsWith(':"dictionaries"')) return null;
    at = raw.indexOf('"rows"', at);
    if (at < 0) return null;
    at = raw.indexOf(':', at);
    if (at < 0) return null;
    at = raw.indexOf('[', at);
    if (at < 0) return null;
    final start = at;

    // The rows are a JSON array: find its matching close bracket,
    // skipping over strings (a dictionary title can contain a bracket).
    var depth = 1;
    var i = start + 1;
    var inString = false;
    var escaped = false;
    while (i < raw.length) {
      final c = raw.codeUnitAt(i);
      if (escaped) {
        escaped = false;
      } else if (inString) {
        if (c == 0x5C) escaped = true;
        if (c == 0x22) inString = false;
      } else if (c == 0x22) {
        inString = true;
      } else if (c == 0x5B) {
        depth++;
      } else if (c == 0x5D) {
        depth--;
        if (depth == 0) break;
      }
      i++;
    }
    if (depth != 0) return null;
    return jsonDecode(raw.substring(start, i + 1)) as List<dynamic>;
  }

  /// Write the app's dictionary list as a dexie export Yomitan can
  /// read.
  static String export(DictionaryCollection collection) {
    // Dexie writes each row as {"$":[key, object], "$types": ...}: the
    // key first, the metadata second. A flat object would not re-import
    // into Yomitan, and this app's own parser expects the wrapper.
    final rows = [
      for (var i = 0; i < collection.dictionaries.length; i++)
        {
          r'$': [i + 1, collection.dictionaries[i].toYomitanRow()],
          r'$types': {
            r'$': {'': 'arrayNonindexKeys'},
          },
        },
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
