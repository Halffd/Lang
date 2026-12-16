// Non-PDF text extraction in [DocumentReader.extractCurrentPageText].
//
// The popup dictionary hit-tests RenderParagraph through the render tree, and
// a rendered EPUB chapter has none (the body is a platform HTML view), so the
// screen pulls the text out of the chapter the viewer is showing instead. The
// code that has to hold:
//
//   1. a non-PDF fileType reaches its viewer branch at all, rather than the
//      paste-text landing the screen shows for no document: 'epub' (in any
//      case) builds an [EpubView], 'txt' builds the text-file viewer, and the
//      image branches build the manga reader;
//   2. only the epub branch hands text back: a manga/cbz archive has none, so
//      extraction stays null rather than inventing text;
//   3. nothing is handed back before the document has been read: with no
//      chapter loaded there is nothing to return, and the call must not throw.
//
// The EPUB fixture is built in memory so the test is deterministic, network
// free, and does not depend on the host filesystem: `archive` (already a
// direct dependency, used by the CBZ reader) writes the exact zip epubx
// parses, and the same package decodes it, so the round-trip is the real one.
// That round-trip is asserted too, because it is what the epub branch reads
// its text out of.
//
// What this file cannot verify, and why — recorded so the gap is not mistaken
// for coverage:
//
//   The text of the chapter on screen. Building the document needs a real
//   file read plus a real zip/epubx parse, and the parse future never
//   completes under the fake test clock: `DocumentReader`'s load future stays
//   pending no matter how long [WidgetTester.runAsync] waits (verified here —
//   the txt branch's `FutureBuilder` keeps its `CircularProgressIndicator` and
//   `EpubView`'s `onDocumentLoaded` never fires, so `_epubBook` is never
//   assigned), and the epub list's `ItemScrollController` is never attached
//   (driving it with `EpubController.jumpTo` throws "Null check operator used
//   on a null value" in scrollable_positioned_list), so `currentValue` — the
//   chapter the viewer reports — cannot be produced either. Extracting that
//   chapter's text therefore stays unverified in this harness.
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:epub_view/epub_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lang/core/services/storage_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/presentation/widgets/document_reader.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Text unique to the first chapter, so a chapter mix-up cannot pass by
/// matching text that also lives in the second chapter.
const _firstChapterMarker = '第一章の文字';
const _secondChapterMarker = '第三章の文字';

/// Headwords a reader of this document would look up.
const _firstChapterWord = '朝の挨拶';
const _secondChapterWord = '習慣と未来';

String _chapterHtml(String marker, String word) => '<?xml version="1.0" '
    'encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
    '<head><title>$marker</title></head>'
    '<body><h1>$marker</h1>'
    '<p>$word を勉強します。</p>'
    '<p><&#x3053;&#x3093;&#x306b;&#x3061;&#x306f;></p>'
    '</body></html>';

/// The OPF's `tocncx` spine and navMap drive which files epubx treats as
/// chapters, in spine order.
String _contentOpf() => '<?xml version="1.0" encoding="utf-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
    'unique-identifier="bookid">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:title>extract coverage</dc:title><dc:language>ja</dc:language>'
    '<dc:identifier id="bookid">urn:uuid:extract-cover</dc:identifier>'
    '</metadata>'
    '<manifest>'
    '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
    '<item id="c1" href="ch1.html" media-type="application/xhtml+xml"/>'
    '<item id="c2" href="ch2.html" media-type="application/xhtml+xml"/>'
    '</manifest>'
    '<spine toc="ncx"><itemref idref="c1"/><itemref idref="c2"/></spine>'
    '</package>';

String _tocNcx() => '<?xml version="1.0" encoding="utf-8"?>'
    '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
    '<head><meta name="dtb:uid" content="urn:uuid:extract-cover"/></head>'
    '<docTitle><text>extract coverage</text></docTitle>'
    '<navMap>'
    '<navPoint id="np1" playOrder="1">'
    '<navLabel><text>$_firstChapterMarker</text></navLabel>'
    '<content src="ch1.html"/></navPoint>'
    '<navPoint id="np2" playOrder="2">'
    '<navLabel><text>$_secondChapterMarker</text></navLabel>'
    '<content src="ch2.html"/></navPoint>'
    '</navMap></ncx>';

/// A two-chapter EPUB as bytes.
///
/// The mimetype entry is stored uncompressed and first, which is what the
/// OCF spec requires and what makes the archive readable as an EPUB.
Uint8List _buildEpubBytes() {
  final archive = Archive();
  final mimetype = ArchiveFile.string('mimetype', 'application/epub+zip')
    ..compression = CompressionType.none;
  archive.add(mimetype);
  final metaInf = ArchiveFile('META-INF/', 0, const <int>[])..isFile = false;
  archive.add(metaInf);
  archive.add(ArchiveFile.string(
      'META-INF/container.xml',
      '<?xml version="1.0"?><container version="1.0" '
          'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/content.opf" '
          'media-type="application/oebps-package+xml"/></rootfiles>'
          '</container>'));
  final oebps = ArchiveFile('OEBPS/', 0, const <int>[])..isFile = false;
  archive.add(oebps);
  archive.add(ArchiveFile.string('OEBPS/content.opf', _contentOpf()));
  archive.add(ArchiveFile.string('OEBPS/toc.ncx', _tocNcx()));
  archive.add(ArchiveFile.string(
      'OEBPS/ch1.html', _chapterHtml(_firstChapterMarker, _firstChapterWord)));
  archive.add(ArchiveFile.string(
      'OEBPS/ch2.html', _chapterHtml(_secondChapterMarker, _secondChapterWord)));
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String epubPath;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('reader_extract_');
    epubPath = '${tempDir.path}/lesson.epub';
    File(epubPath).writeAsBytesSync(_buildEpubBytes());
  });

  tearDownAll(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<AppState> makeAppState() async {
    final storage = StorageService();
    await storage.init();
    return AppState(storage);
  }

  Widget wrap(Widget child) => MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        // a non-zero viewport: the epub viewer builds a scrollable list
        // whose layout is skipped at zero size
        data: const MediaQueryData(size: Size(800, 1200)),
        child: child,
      ),
    ),
  );

  /// Pumps [DocumentReader] and returns its state.
  Future<DocumentReaderState> pumpReader(
    WidgetTester tester, {
    required String filePath,
    required String fileType,
  }) async {
    final appState = await makeAppState();
    final key = GlobalKey<DocumentReaderState>();
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: appState,
      child: wrap(DocumentReader(
        key: key,
        filePath: filePath,
        fileType: fileType,
      )),
    ));
    return key.currentState!;
  }

  /// Lets the reader's async branch (manga image listing, and the document
  /// loads that cannot finish under the fake clock) run as far as it will.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  group('DocumentReader fileType routing', () {
    testWidgets('an epub fileType, any case, builds the epub viewer',
        (tester) async {
      final state = await pumpReader(
        tester,
        filePath: epubPath,
        fileType: 'EPUB',
      );
      await settle(tester);

      // the epub branch, not the paste-text landing and not the manga
      // image branch: an EpubView is in the tree
      expect(find.byType(EpubView), findsOneWidget,
          reason: 'the reader must route a non-PDF epub to the epub viewer');
      expect(find.byType(SelectableText), findsNothing,
          reason: 'an EPUB is not read through the SelectableText viewer');

      // the controller the viewer was built with is the one the reader
      // keeps, so the text it would extract comes from that viewer
      final controller =
          tester.widget<EpubView>(find.byType(EpubView)).controller;
      expect(controller.document, isNotNull);
      // still reading: this harness cannot complete the parse (see the
      // note at the top of the file), so the chapter is not reported yet
      expect(controller.currentValue, isNull);

      // nothing to extract before the document is read, and no throw
      expect(await state.extractCurrentPageText(), isNull);
    });

    testWidgets('a txt fileType builds the text-file viewer, not the epub one',
        (tester) async {
      final txtPath = '${tempDir.path}/lesson.txt';
      File(txtPath).writeAsStringSync('日本語を勉強します。');

      await pumpReader(tester, filePath: txtPath, fileType: 'txt');
      await settle(tester);

      // the txt branch reads the file through a FutureBuilder and renders
      // the text selectably; it must not fall into another viewer
      expect(find.byType(EpubView), findsNothing,
          reason: 'txt is not an epub');
      expect(find.byType(FutureBuilder<String>), findsOneWidget,
          reason: 'the txt viewer is the file-reading branch');
    });
  });

  group('DocumentReader.extractCurrentPageText', () {
    testWidgets('an epub before its document is read returns null, not a crash',
        (tester) async {
      final state = await pumpReader(
        tester,
        filePath: epubPath,
        fileType: 'epub',
      );

      // no settle: the document has not been read
      expect(await state.extractCurrentPageText(), isNull,
          reason: 'no chapter has been read, so there is nothing to return');
    });

    testWidgets('a manga archive returns null: images carry no text',
        (tester) async {
      // a cbz with no images in it
      final mangaPath = '${tempDir.path}/manga.cbz';
      File(mangaPath).writeAsBytesSync(
          ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.string(
                'a.txt',
                'not an image',
              ))));

      final state = await pumpReader(
        tester,
        filePath: mangaPath,
        fileType: 'cbz',
      );
      await settle(tester);

      expect(await state.extractCurrentPageText(), isNull,
          reason: 'an image archive has no text to hand the dictionary');
    });
  });

  group('the epub the reader extracts from', () {
    // Not the reader itself: the fixture the branch reads. Parsed through
    // the same library and the same bytes the reader hands it, so the two
    // chapters and their XHTML — the material extractCurrentPageText
    // returns — are known to be really there.
    test('parses into the chapters extraction would read', () async {
      final book = await EpubDocument.openData(_buildEpubBytes());

      expect(book.Chapters, isNotNull);
      expect(book.Chapters, hasLength(2));

      final first = book.Chapters!.first;
      final second = book.Chapters!.last;
      expect(first.HtmlContent, isNotNull);
      expect(second.HtmlContent, isNotNull);

      // the first spine item opens first, and each chapter's own text is
      // in its own content: swapping them would break extraction
      expect(first.HtmlContent, contains(_firstChapterMarker));
      expect(first.HtmlContent, contains(_firstChapterWord));
      expect(second.HtmlContent, contains(_secondChapterMarker));
      expect(second.HtmlContent, contains(_secondChapterWord));
      expect(first.HtmlContent, isNot(contains(_secondChapterWord)));
    });
  });
}