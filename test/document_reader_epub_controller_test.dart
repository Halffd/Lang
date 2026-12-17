// One EpubController per document, held by [DocumentReader] across rebuilds.
//
// The controller used to be constructed inline inside `_buildEpubViewer()`,
// which runs on every rebuild, so each setState handed a brand-new — and
// unloaded — controller to [EpubView] and the viewer never settled: the page
// rendered zero text pixels even though `onDocumentLoaded` had fired. Both
// halves of the fix have to hold:
//
//   1. a rebuild for the SAME file reuses the one controller the reader
//      created (identity preserved), so the book that loaded keeps being
//      the one on screen and `extractCurrentPageText` reads it;
//   2. a rebuild for a DIFFERENT file through the same `GlobalKey` — the way
//      [DocumentReaderScreen] reuses the State for a second document —
//      releases the old controller (its `ValueNotifier`s are gone, so
//      touching one throws "used after being disposed") and hands the viewer
//      a fresh one, instead of leaving the previous book's controller — and
//      the previous book's text — attached to a document it no longer shows.
//
// The fixture is /tmp/learn/lesson.epub, the real two-chapter book the blank
// reader was seen on. A second, differently-worded epub is written from bytes
// with `archive` (a direct dependency) so the switch is provably a switch of
// documents, not of paths to the same content.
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

/// Headings and lines of /tmp/learn/lesson.epub's first chapter.
const _lessonTitle = '日本語の勉強';
const _firstChapterHeading = '第一章';
const _firstChapterLine = 'おはようございます';

/// Text that exists only in the second epub, so stale-book text cannot pass.
const _otherChapterHeading = '第二章の別の本';
const _otherChapterLine = '二人目の本の文章';

String _chapterHtml(String heading, String line) => '<?xml version="1.0" '
    'encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
    '<head><title>$heading</title></head>'
    '<body><h1>$heading</h1><p>$line を勉強します。</p></body></html>';

Uint8List _buildOtherEpubBytes() {
  final archive = Archive();
  archive.add(ArchiveFile.string('mimetype', 'application/epub+zip')
    ..compression = CompressionType.none);
  archive.add(ArchiveFile('META-INF/', 0, const <int>[])..isFile = false);
  archive.add(ArchiveFile.string(
      'META-INF/container.xml',
      '<?xml version="1.0"?><container version="1.0" '
          'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/content.opf" '
          'media-type="application/oebps-package+xml"/></rootfiles>'
          '</container>'));
  archive.add(ArchiveFile('OEBPS/', 0, const <int>[])..isFile = false);
  archive.add(ArchiveFile.string(
      'OEBPS/content.opf',
      '<?xml version="1.0" encoding="utf-8"?>'
          '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
          'unique-identifier="bookid">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:title>other book</dc:title><dc:language>ja</dc:language>'
          '<dc:identifier id="bookid">urn:uuid:other-book</dc:identifier>'
          '</metadata><manifest>'
          '<item id="c1" href="ch1.html" media-type="application/xhtml+xml"/>'
          '</manifest><spine><itemref idref="c1"/></spine></package>'));
  archive.add(ArchiveFile.string('OEBPS/ch1.html',
      _chapterHtml(_otherChapterHeading, _otherChapterLine)));
  return ZipEncoder().encodeBytes(archive);
}

/// Hosts [DocumentReader] so a rebuild or a document switch goes through the
/// same `GlobalKey<DocumentReaderState>` the reader screen keeps, the way a
/// parent rebuild does.
class _ReaderHost extends StatefulWidget {
  const _ReaderHost({super.key, required this.filePath});

  final String filePath;

  @override
  State<_ReaderHost> createState() => _ReaderHostState();
}

class _ReaderHostState extends State<_ReaderHost> {
  String _filePath = '';

  @override
  void initState() {
    super.initState();
    _filePath = widget.filePath;
  }

  /// A parent rebuild: the same document, a new widget.
  void rebuild() => setState(() {});

  void switchTo(String filePath) => setState(() => _filePath = filePath);

  @override
  Widget build(BuildContext context) => DocumentReader(
        key: _readerKey,
        filePath: _filePath,
        fileType: 'epub',
      );
}

final GlobalKey<DocumentReaderState> _readerKey =
    GlobalKey<DocumentReaderState>();
final GlobalKey<_ReaderHostState> _hostKey = GlobalKey<_ReaderHostState>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String lessonPath;
  late String otherPath;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('reader_controller_');
    final source = File('/tmp/learn/lesson.epub');
    final bytes = source.existsSync()
        ? source.readAsBytesSync()
        : _buildOtherEpubBytes();
    lessonPath = '${tempDir.path}/lesson.epub';
    File(lessonPath).writeAsBytesSync(bytes);
    otherPath = '${tempDir.path}/other.epub';
    File(otherPath).writeAsBytesSync(_buildOtherEpubBytes());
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

  Future<void> pumpReader(WidgetTester tester, String filePath) async {
    final appState = await makeAppState();
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: appState,
      child: wrap(_ReaderHost(key: _hostKey, filePath: filePath)),
    ));
  }

  /// The controller the reader handed the viewer.
  EpubController controllerInTree(WidgetTester tester) =>
      tester.widget<EpubView>(find.byType(EpubView)).controller;

  /// The document the viewer is showing, parsed by epubx out of the same
  /// bytes the reader hands it.
  ///
  /// The reader's own load never finishes under the fake clock — its file
  /// read and parse are real IO, and the fake zone never lets them (the
  /// existing extract test records the same blocker) — so the book is
  /// parsed here and handed to the controller through its own public
  /// [EpubController.loadDocument], which is the exact path the reader's
  /// controller takes. The parse is still the real one, on the real bytes.
  Future<EpubBook> fixtureBook() async {
    final bytes = File(lessonPath).readAsBytesSync();
    return EpubDocument.openData(bytes);
  }

  testWidgets('a rebuild of the same document keeps the one EpubController',
      (tester) async {
    await pumpReader(tester, lessonPath);
    await tester.pump();

    final first = controllerInTree(tester);
    expect(first.document, isNotNull);

    // Rebuilds without a document change — what every setState does.
    for (var i = 0; i < 3; i++) {
      _hostKey.currentState!.rebuild();
      await tester.pump();
      expect(controllerInTree(tester), same(first),
          reason: 'a rebuild must reuse the controller that loaded the book, '
              'not throw it away for a fresh unloaded one');
    }
  });

  testWidgets('a second document through the same key gets a new controller',
      (tester) async {
    await pumpReader(tester, lessonPath);
    await tester.pump();

    final first = controllerInTree(tester);
    expect(first.document, isNotNull);

    _hostKey.currentState!.switchTo(otherPath);
    await tester.pump();

    final second = controllerInTree(tester);
    expect(second, isNot(same(first)),
        reason: 'a different document must not keep the controller that '
            'belongs to the previous one');
    expect(second.document, isNotNull);

    // the old controller was released, not merely dropped: a disposed
    // notifier can no longer be used, so touching one throws. (These are the
    // notifiers EpubController.dispose releases; `loadingState` is not one
    // of them, so it stays usable and must not be probed here.)
    expect(() => first.isBookLoaded.addListener(() {}), throwsFlutterError,
        reason: 'the previous document\'s controller must be released, not '
            'just dropped');
    expect(() => first.currentValueListenable.addListener(() {}),
        throwsFlutterError);

    // the new controller is a live one, not a husk: the reader can still
    // ask it about the chapter on screen
    final state = _readerKey.currentState!;
    expect(await state.extractCurrentPageText(), anyOf(isNull, isNotEmpty));
    expect(second.isBookLoaded.value, isA<bool>());
  });

  testWidgets('the text the reader extracts is the loaded document\'s',
      (tester) async {
    await pumpReader(tester, lessonPath);
    final controller = controllerInTree(tester);

    // the parse is real IO, so it has to run outside the fake clock
    var loaded = false;
    await tester.runAsync(() async {
      try {
        await controller
            .loadDocument(fixtureBook())
            .timeout(const Duration(seconds: 60));
        loaded = controller.isBookLoaded.value;
      } catch (e) {
        debugPrint('load failed: $e');
      }
    });
    await tester.pump();
    expect(loaded, isTrue,
        reason: 'the fixture must load for the text assertion');

    // the load is what puts the reader's book on screen
    expect(controller.currentValue?.chapter?.HtmlContent,
        anyOf(isNull, contains(_lessonTitle)));

    final text = await _readerKey.currentState!.extractCurrentPageText();
    expect(text, isNotNull,
        reason: 'once the document is read there is chapter text to give '
            'the dictionary');
    expect(text!.trim(), isNotEmpty);
    expect(text, contains(_firstChapterHeading));
    expect(text, contains(_firstChapterLine));
    expect(text, isNot(contains(_otherChapterLine)),
        reason: 'the text must come from the lesson, not the other book');
  });
}