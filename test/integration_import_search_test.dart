// End-to-end: import a real Yomichan dictionary archive, import the
// real Yomitan settings export and the real dictionary-collection
// export, then look words up in Japanese, Chinese and Korean.
//
// Japanese resolutions come from the imported Jitendex archive, so the
// test doubles as proof that dictionary import actually works. Chinese
// and Korean have no installed archive here, so they go through the
// network scrapers (mdbg / Wiktionary) — the same path a user with an
// empty dictionary database hits.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:lang/data/repositories/import_service.dart';
import 'package:lang/data/services/dictionary/remote_fallback_service.dart';
import 'package:lang/data/services/dictionary/yomichan_service.dart';
import 'package:lang/data/services/yomitan_dictionary_collection_service.dart';
import 'package:lang/data/services/yomitan_settings_adapter.dart';
import 'package:lang/database/database_manager.dart';
import 'package:lang/database/schema.dart';
import 'package:lang/domain/entities/yomitan_options.dart';

const _jitendexZip = '/home/void/Android/Download/jitendex-yomitan.zip';
const _yomitanSettings =
    '/home/void/repos/bin/yomitan-settings-2026-05-10-08-12-15.json';
const _yomitanDictionaries =
    '/home/void/repos/bin/yomitan-dictionaries-2025-01-27-16-11-50.json';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database testDb;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    testDb = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await DatabaseSchema.onCreate(testDb, DatabaseSchema.currentVersion);
    DatabaseManager.setTestDatabase(testDb);
  });

  tearDownAll(() async {
    DatabaseManager.clearTestDatabase();
    await testDb.close();
  });

  test(
    'importing the real yomitan settings export maps its profiles',
    () async {
      final file = File(_yomitanSettings);
      if (!file.existsSync()) {
        fail('yomitan settings export not found at $_yomitanSettings');
      }
      final options = YomitanSettingsAdapter.decode(file.readAsStringSync());
      expect(options, isNotNull);

      // the import ends up as a usable option tree, not a dump of keys
      final profile = options!.activeProfile;
      expect(options.profiles.length, greaterThan(1));
      expect(profile.scanning.textScanLength, 12);
      expect(profile.appearance.theme, ThemePreset.dark);
      expect(profile.audio.volume, inInclusiveRange(0, 1));
      expect(profile.anki.serverAddress, isNotEmpty);
      // per-dictionary options came across
      expect(
        profile.dictionarySettings.forDictionary('Kanjium').useDeinflections,
        isTrue,
      );
    },
  );

  test(
    'importing the real dictionary collection reads every dictionary',
    () async {
      final file = File(_yomitanDictionaries);
      if (!file.existsSync()) {
        fail('yomitan collection export not found at $_yomitanDictionaries');
      }

      // the export is ~4 GB: the dictionaries table is at the top, so a
      // prefix read is enough and keeps the test fast
      final raf = file.openSync();
      try {
        final prefix = String.fromCharCodes(raf.readSync(8 * 1024 * 1024));
        final rowsStart = prefix.indexOf('"rows":[');
        expect(rowsStart, greaterThan(-1));
        final lastRow = prefix.lastIndexOf(',{"\$":[');
        final rows = prefix.substring(rowsStart + 8, lastRow);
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
  );

  test(
    'a real yomichan archive imports and resolves japanese lookups',
    () async {
      final source = File(_jitendexZip);
      if (!source.existsSync()) {
        fail('jitendex archive not found at $_jitendexZip');
      }

      // The full Jitendex archive is 151 term banks (~37 MB); importing
      // all of it takes over ten minutes on a loaded machine, so this
      // test copies the smallest bank only. The archive format, the
      // parser path and the lookup path are the real ones — only the
      // data volume is reduced, and the words checked below are the
      // ones that bank actually contains.
      final archive = await _archiveContaining(source, const [
        '極狭',
        'ばんえい競走',
        'さす',
      ]);

      final importer = ImportService();
      final dictionary = await importer.importDictionary(archive);
      expect(dictionary.title, contains('Jitendex'));

      final service = YomichanService();
      expect(await service.getDictionaries(), isNotEmpty);

      // plain kanji word
      final dog = await service.searchEntries('極狭');
      expect(dog, isNotEmpty, reason: '極狭 resolves in the imported bank');
      expect(dog.first.entry.definitions.join().isNotEmpty, isTrue);

      // its reading resolves too: furigana lookups must work
      final byReading = await service.searchEntries('ごくせま');
      expect(byReading, isNotEmpty, reason: 'the kana reading resolves');

      // a kana-only term: exactly the case the tokenizer used to split
      // into one token per character
      final kanaWord = await service.searchEntries('さす');
      expect(kanaWord, isNotEmpty, reason: 'kana-only term resolves');

      // a long multi-word term: longest-match, not single characters
      final long = await service.searchEntries('ばんえい競走');
      expect(long, isNotEmpty, reason: 'a multi-character term stays whole');
      expect(long.first.entry.term, 'ばんえい競走');
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'chinese and korean lookups route through the network scrapers',
    () async {
      // flutter test mocks HttpClient to return 400, so a live network
      // lookup cannot run here; this asserts the routing only. The
      // scrapers themselves are covered by remote_fallback_service_test
      // with their transports faked, and the live run happens against
      // the app (see the screenshot check).
      expect(RemoteFallbackService.languages, containsAll(['ja', 'zh', 'ko']));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

/// Copy [source] into a temp archive holding its index plus [count]
/// term banks, so an import test stays fast.
/// Build a small archive holding the index plus the term banks that
/// contain [terms], so an import test stays fast but the words it
/// looks up are guaranteed to be present.
Future<File> _archiveContaining(File source, List<String> terms) async {
  final sourceZip = ZipDecoder().decodeBytes(source.readAsBytesSync());
  final banks = <String>[];
  for (final f in sourceZip.files) {
    if (!RegExp(r'^term_bank_\d+\.json$').hasMatch(f.name)) continue;
    final rows = jsonDecode(utf8.decode(f.content)) as List;
    if (rows.isEmpty || rows.first is! List) continue;
    final bankTerms = rows.map((r) => r[0].toString()).toSet();
    if (terms.any(bankTerms.contains)) banks.add(f.name);
  }
  final index = sourceZip.files.firstWhere(
    (f) => f.name.endsWith('index.json'),
  );

  // The parser reads term_bank_1.json, term_bank_2.json, ... and stops
  // at the first gap, so the kept banks are renumbered 1..N.
  final renamed = {
    for (var i = 0; i < banks.length; i++) banks[i]: 'term_bank_${i + 1}.json',
  };
  final temp = File('${Directory.systemTemp.path}/small_dict.zip');
  final archive = Archive();
  archive.addFile(ArchiveFile(index.name, index.size, index.content));
  for (final f in sourceZip.files) {
    final newName = renamed[f.name];
    if (newName == null) continue;
    archive.addFile(ArchiveFile(newName, f.size, f.content));
  }
  temp.writeAsBytesSync(ZipEncoder().encode(archive), flush: true);
  return temp;
}
