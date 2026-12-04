import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/data/services/yomitan_dictionary_collection_service.dart';

/// A minimal dexie dump with the tables Yomitan writes, holding two
/// dictionary rows.
const _dexieExport = '''
{
  "formatName": "dexie",
  "formatVersion": 1,
  "data": {
    "databaseName": "dict",
    "databaseVersion": 6,
    "tables": [
      {"name": "dictionaries", "schema": "++,title,version", "rowCount": 2}
    ],
    "data": [
      {"tableName": "dictionaries", "inbound": false, "rows": [
        {"title": "新和英", "revision": "Shinwaei1", "version": 3,
         "counts": {"terms": {"total": 152202}, "kanji": {"total": 0}}},
        {"title": "日本語文法辞典(全集)", "revision": "DOJG_v1.01", "version": 3,
         "counts": {"terms": {"total": 535}, "kanji": {"total": 0}}}
      ]}
    ]
  }
}
''';

void main() {
  test('parses a dexie export into a collection', () {
    final collection = YomitanDictionaryCollectionService.parse(_dexieExport);

    expect(collection, isNotNull);
    expect(collection!.dictionaries, hasLength(2));

    final first = collection.dictionaries.first;
    expect(first.title, '新和英');
    expect(first.revision, 'Shinwaei1');
    expect(first.version, 3);
    expect(first.termCount, 152202);
    expect(first.kanjiCount, 0);
    expect(collection.totalTerms, 152737);
  });

  test('dexie wrapped rows unwrap to their dictionary metadata', () {
    const export = '''
{
  "formatName": "dexie",
  "formatVersion": 1,
  "data": {
    "tables": [],
    "data": [
      {"tableName": "dictionaries", "inbound": false, "rows": [
        {"\$":[1,{"title":"新和英","revision":"Shinwaei1","version":3,
                   "counts":{"terms":{"total":152202}}}],
         "\$types":{"\$":{"":"arrayNonindexKeys"}}},
        {"\$":[2,{"title":"KANJIDIC (English)","version":3}],
         "\$types":{"\$":{"":"arrayNonindexKeys"}}}
      ]}
    ]
  }
}
''';
    final collection = YomitanDictionaryCollectionService.parse(export);

    expect(collection, isNotNull);
    expect(collection!.dictionaries, hasLength(2));
    expect(collection.dictionaries.first.title, '新和英');
    expect(collection.dictionaries.first.termCount, 152202);
  });

  test('rejects files that are not dexie exports', () {
    expect(
      YomitanDictionaryCollectionService.parse('{"hello": "world"}'),
      isNull,
    );
    expect(YomitanDictionaryCollectionService.parse('not json'), isNull);
    expect(YomitanDictionaryCollectionService.parse('[]'), isNull);
    expect(
      YomitanDictionaryCollectionService.parse('{"formatName": "zip"}'),
      isNull,
    );
  });

  test('a dexie dump with no dictionaries table is an empty collection', () {
    final collection = YomitanDictionaryCollectionService.parse(
      '{"formatName":"dexie","data":{"tables":[],"data":[]}}',
    );
    expect(collection, isNotNull);
    expect(collection!.isEmpty, isTrue);
  });

  test('export writes a dexie-shaped dump round-trips', () {
    final collection = DictionaryCollection([
      const CollectionDictionary(
        title: 'Jitendex',
        revision: '2023-12-12',
        termCount: 300000,
        kanjiCount: 12,
      ),
    ]);

    final json = YomitanDictionaryCollectionService.export(collection);
    final parsed = YomitanDictionaryCollectionService.parse(json);

    expect(parsed, isNotNull);
    expect(parsed!.dictionaries, hasLength(1));
    expect(parsed.dictionaries.first.title, 'Jitendex');
    expect(parsed.dictionaries.first.revision, '2023-12-12');
    expect(parsed.dictionaries.first.termCount, 300000);
    expect(parsed.dictionaries.first.kanjiCount, 12);
  });

  test(
    'the real yomitan-dictionaries export parses (head of the file only)',
    () {
      final file = File(
        '${Platform.environment['HOME']}/repos/bin/'
        'yomitan-dictionaries-2025-01-27-16-11-50.json',
      );
      if (!file.existsSync()) return;

      // the export is ~4 GB; the dictionaries table sits near the top,
      // so read a prefix synchronously and cut out its first rows
      final raf = file.openSync();
      try {
        final prefix = String.fromCharCodes(raf.readSync(8 * 1024 * 1024));
        final rowsStart = prefix.indexOf('"rows":[');
        expect(rowsStart, greaterThan(-1), reason: 'dictionaries table found');
        // each dexie row is {"$":[id,{...}],"$types":{...}}; the cut
        // point is the start of the next wrapped row, which leaves only
        // complete rows in the slice
        final nextRow = prefix.lastIndexOf(',{"\$":[');
        expect(nextRow, greaterThan(rowsStart));
        final rows = prefix.substring(rowsStart + 8, nextRow);
        final wrapped =
            '{"formatName":"dexie","formatVersion":1,"data":{"tables":[],'
            '"data":[{"tableName":"dictionaries","rows":[$rows]}]}}';

        final collection = YomitanDictionaryCollectionService.parse(wrapped);
        expect(collection, isNotNull);
        expect(collection!.dictionaries.length, greaterThan(5));
        expect(collection.dictionaries.first.title, isNotEmpty);
      } finally {
        raf.closeSync();
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
