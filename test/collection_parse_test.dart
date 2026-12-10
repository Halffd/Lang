// The app already reads this exact collection format (a Yomitan dexie
// export); what it must not do is load 4 GB to list 36 dictionaries.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lang/data/services/yomitan_dictionary_collection_service.dart';

const _export = '/host/bin/yomitan-dictionaries-2025-01-27-16-11-50.json';

void main() {
  test('parses the dexie export from disk', () {
    final collection = YomitanDictionaryCollectionService.parseFile(
      File(_export),
    );
    expect(collection, isNotNull);
    expect(collection!.dictionaries, hasLength(36));
    final titles = collection.dictionaries.map((d) => d.title).toList();
    stderr.writeln('first: ${titles.take(5).join(', ')}');
    expect(titles.first, '新和英');
    expect(titles, contains('Jitendex [2023-12-12]'));
    expect(collection.totalTerms, greaterThan(3000000));
  });

  test('rejects json that is not a dexie dump', () {
    expect(YomitanDictionaryCollectionService.parse('{"a":1}'), isNull);
    expect(YomitanDictionaryCollectionService.parse('[]'), isNull);
    expect(YomitanDictionaryCollectionService.parse('not json'), isNull);
    // a dexie dump with no dictionaries table is an empty collection
    expect(
      YomitanDictionaryCollectionService.parse(
        '{"formatName":"dexie","data":{"data":[]}}',
      ),
      isNotNull,
    );
  });

  test('round-trips its own export', () {
    const c = DictionaryCollection([
      CollectionDictionary(
        title: 'Jitendex',
        revision: '3.1',
        version: 3,
        termCount: 290488,
      ),
    ]);
    final back = YomitanDictionaryCollectionService.parse(
      YomitanDictionaryCollectionService.export(c),
    );
    expect(back, isNotNull);
    expect(back!.dictionaries, hasLength(1));
    expect(back.dictionaries.single.title, 'Jitendex');
    expect(back.dictionaries.single.termCount, 290488);
  });

  test('an import of the head only is not an import of the whole file', () {
    // the parse must succeed on a truncated read: the tables behind the
    // dictionaries table are gigabytes of terms
    final f = File(_export);
    final handle = f.openSync();
    final head = utf8.decode(handle.readSync(1 << 20), allowMalformed: true);
    handle.closeSync();
    expect(head.length, lessThan(f.lengthSync()));
    final collection = YomitanDictionaryCollectionService.parse(head);
    expect(collection!.dictionaries, hasLength(36));
  });
}
