import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:lang/core/services/file_picker_service.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/presentation/widgets/bounded_input.dart';
import 'package:lang/presentation/widgets/document_browser_dialog.dart';
import 'package:lang/presentation/widgets/document_reader.dart';
import 'package:lang/presentation/widgets/app_context_menu.dart';
import 'package:lang/core/services/popup_dictionary_controller.dart';
import 'package:lang/core/services/word_card_generator.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:provider/provider.dart';

class DocumentReaderScreen extends StatefulWidget {
  final String? filePath;
  final String? fileType;
  final bool isMangaMode;

  const DocumentReaderScreen({
    super.key,
    this.filePath,
    this.fileType,
    this.isMangaMode = false,
  });

  @override
  State<DocumentReaderScreen> createState() => DocumentReaderScreenState();
}

class DocumentReaderScreenState extends State<DocumentReaderScreen> {
  final GlobalKey<DocumentReaderState> _documentReaderKey =
      GlobalKey<DocumentReaderState>();

  /// Word cards for the page on screen.
  ///
  /// The same shared generator the speech and OCR screens use, so the
  /// pipeline (tokenize, enrich, dedupe, cap) lives in one place.
  final WordCardGenerator _pageCards = WordCardGenerator();

  /// Words already generated for this document, so switching pages
  /// accumulates a deck rather than restarting on every page.
  List<AnalyzedWord> _cards = const [];

  bool _cardsBusy = false;
  final TextEditingController _pageController = TextEditingController();
  final TextEditingController _textController = TextEditingController();
  int _currentPage = 1;
  int _totalPages = 1;
  String? _currentFilePath;
  String? _currentFileType;
  bool _showControls = true;
  String _pastedText = '';

  @override
  void initState() {
    super.initState();
    _pageController.text = '1';
    _currentFilePath = widget.filePath;
    _currentFileType = widget.fileType;
    // reading is driven by the field itself — no submit button
    _textController.text = _pastedText;
    _textController.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _textController.removeListener(_onTextChanged);
    _textController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  /// Text mode is entered and left purely by the content of the field, so
  /// there is no "Read" button to press.
  void _onTextChanged() {
    final text = _textController.text;
    final trimmed = text.trim();
    final isText = _currentFilePath == null && trimmed.isNotEmpty;
    if (isText == (_currentFileType == 'text') && trimmed == _pastedText) {
      return;
    }
    setState(() {
      _pastedText = trimmed;
      if (isText) {
        _currentFilePath = null;
        _currentFileType = 'text';
        _currentPage = 1;
        _totalPages = 1;
        _pageController.text = '1';
      } else {
        // emptied the field: back to the landing screen
        _currentFileType = null;
      }
    });
  }

  /// Extract the current page's text.
  ///
  /// null for the document types whose text is not extractable here
  /// (manga images, for instance).
  Future<String?> _pageText() async {
    final reader = _documentReaderKey.currentState;
    if (reader == null) return null;
    if (_currentFileType == 'text') return _pastedText;
    return reader.extractCurrentPageText();
  }

  /// Look a word up in the popup dictionary, from the page on screen.
  Future<void> _lookupPageWord() async {
    final text = await _pageText();
    if (text == null || text.trim().isEmpty || !mounted) return;
    await PopupDictionaryController.instance.showLookupFor(text);
  }

  /// Generate word cards for the page on screen.
  Future<void> _generatePageCards() async {
    if (_cardsBusy) return;
    final text = await _pageText();
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() => _cardsBusy = true);
    final appState = context.read<AppState>();
    final result = await _pageCards.generate(
      text,
      appState.learningLanguage,
      wiktionaryOverride: appState.wiktionaryLanguage,
    );
    if (!mounted) return;
    setState(() {
      _cardsBusy = false;
      _cards = result.cards.toList();
    });
    if (result.newCards.isEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No new word cards for this page')),
      );
    }
  }

  /// The word-card panel, shown beside the document when it has cards.
  Widget _buildCardsPanel(BuildContext context) {
    if (_cards.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Container(
      width: 300,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(left: BorderSide(color: theme.dividerColor)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              children: [
                const Icon(Icons.style, size: 16),
                const SizedBox(width: 6),
                Text(
                  'Word cards (${_cards.length})',
                  style: theme.textTheme.titleSmall,
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: 'Hide cards',
                  onPressed: () => setState(() {
                    _pageCards.clear();
                    _cards = const [];
                  }),
                ),
              ],
            ),
          ),
          Expanded(
            child: _cardsBusy
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: _cards.length,
                    itemBuilder: (context, index) {
                      final card = _cards[index];
                      return ListTile(
                        dense: true,
                        title: Text(card.word),
                        subtitle: Text(
                          card.reading ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: [
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: _toggleControls,
                    child: Stack(
                      children: [
                        if (_currentFilePath != null &&
                            _currentFileType != null)
                          Positioned.fill(
                            child: DocumentReader(
                              key: _documentReaderKey,
                              filePath: _currentFilePath!,
                              fileType: _currentFileType!,
                              isMangaMode: widget.isMangaMode,
                              onPageChanged: (currentPage, totalPages) {
                                setState(() {
                                  _currentPage = currentPage;
                                  _totalPages = totalPages;
                                  _pageController.text = currentPage.toString();
                                });
                              },
                            ),
                          )
                        else if (_currentFileType == 'text')
                          Positioned.fill(
                            child: _TextReaderView(
                              initialText: _pastedText,
                              onOpened: (t) => HistoryService.instance.record(
                                HistoryCategory.document,
                                'Pasted text',
                                subtitle: t.length > 80
                                    ? t.substring(0, 80)
                                    : t,
                              ),
                            ),
                          )
                        else
                          _ReaderLanding(
                            onBrowse: _browseDocuments,
                            onOpenFile: _openFile,
                            onOpenManga: _openMangaFolder,
                          ),
                        if (_showControls &&
                            _currentFileType != null &&
                            _currentFileType != 'txt')
                          _buildNavigationOverlay(),
                        if (_showControls) _buildAppBar(),
                      ],
                    ),
                  ),
                ),
                // Outside the tap-to-toggle detector on purpose: tapping the field
                // to focus it must not hide the controls.
                if (_currentFilePath == null) _buildTextInput(),
              ],
            ),
          ),
          // Word cards sit beside the document, like the speech screen's
          // side panel.
          if (_cards.isNotEmpty) _buildCardsPanel(context),
        ],
      ),
    );
  }

  /// Always-visible multiline input pinned to the bottom. Reading starts as
  /// soon as there is text; clearing it returns to the landing screen.
  Widget _buildTextInput() {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: BoundedInput(
            child: TextField(
              contextMenuBuilder: AppContextMenu.editable,
              controller: _textController,
              minLines: 2,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Paste or type text to read…',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAppBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black.withValues(alpha: 0.7), Colors.transparent],
          ),
        ),
        child: SafeArea(
          child: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: Text(_currentFilePath?.split('/').last ?? 'Reader'),
            actions: [
              // The rendered document is a platform view (PDF/EPUB/
              // manga), which exposes no text to the popup dictionary's
              // hit test — that is why the popup never fired here.
              // Extracting the page's text gives it something to scan.
              IconButton(
                icon: const Icon(Icons.translate),
                onPressed: _lookupPageWord,
                tooltip: 'Look up word on this page',
              ),
              // Word cards use the same shared generator the speech and
              // OCR screens use.
              IconButton(
                icon: const Icon(Icons.style),
                onPressed: _generatePageCards,
                tooltip: 'Word cards for this page',
              ),
              IconButton(
                icon: const Icon(Icons.account_tree_outlined),
                onPressed: _browseDocuments,
                tooltip: 'Browse documents',
              ),
              IconButton(
                icon: const Icon(Icons.folder_open),
                onPressed: _openFile,
                tooltip: 'Open file',
              ),
              IconButton(
                icon: const Icon(Icons.photo_library),
                onPressed: _openMangaFolder,
                tooltip: 'Open manga folder',
              ),
              if (_currentFileType == 'manga' ||
                  _currentFileType == 'cbz' ||
                  _currentFileType == 'folder')
                IconButton(
                  icon: const Icon(Icons.swap_horiz),
                  onPressed: () {
                    setState(() {
                      // Toggle reading direction would require reloading with different mode
                    });
                  },
                  tooltip: 'Toggle reading direction (RTL/LTR)',
                ),
              PopupMenuButton<String>(
                onSelected: (String result) {
                  if (result == 'page_info') {
                    _showPageInfo();
                  } else if (result == 'browse') {
                    _browseDocuments();
                  } else if (result == 'open') {
                    _openFile();
                  }
                },
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  const PopupMenuItem<String>(
                    value: 'browse',
                    child: ListTile(
                      leading: Icon(Icons.account_tree_outlined),
                      title: Text('Browse documents'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'open',
                    child: ListTile(
                      leading: Icon(Icons.folder_open),
                      title: Text('Open'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'page_info',
                    child: ListTile(
                      leading: Icon(Icons.info_outline),
                      title: Text('Page Info'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNavigationOverlay() {
    if (_currentFileType == 'txt') return const SizedBox.shrink();

    return Positioned(
      bottom: 20,
      left: 0,
      right: 0,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Card(
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.all(12.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _currentPage > 1
                      ? () {
                          final state = _documentReaderKey.currentState;
                          if (state != null) {
                            state.goToPreviousPage();
                          }
                        }
                      : null,
                ),
                if (_currentFileType != 'manga' &&
                    _currentFileType != 'cbz' &&
                    _currentFileType != 'folder' &&
                    _currentFileType != 'zip') ...[
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: TextFormField(
                        contextMenuBuilder: AppContextMenu.editable,
                        controller: _pageController,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          hintText: 'Page',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onFieldSubmitted: (value) {
                          int? page = int.tryParse(value);
                          if (page != null &&
                              page >= 1 &&
                              page <= _totalPages) {
                            final state = _documentReaderKey.currentState;
                            if (state != null) {
                              state.goToPage(page);
                            }
                          }
                        },
                      ),
                    ),
                  ),
                  const Text('/'),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '$_totalPages',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$_currentPage / $_totalPages',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _currentPage < _totalPages
                      ? () {
                          final state = _documentReaderKey.currentState;
                          if (state != null) {
                            state.goToNextPage();
                          }
                        }
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Open a path returned by either the native picker or the IDE-style
  /// browser. Kept separate so both entry points share the extension
  /// mapping and the history entry.
  void _openPath(String filePath) {
    final ext = path.extension(filePath).toLowerCase().replaceFirst('.', '');
    final fileType = switch (ext) {
      'pdf' => 'pdf',
      'epub' => 'epub',
      'fb2' => 'fb2',
      'cbz' || 'zip' => 'manga',
      _ => 'txt',
    };

    setState(() {
      _currentFilePath = filePath;
      _currentFileType = fileType;
      _currentPage = 1;
      _totalPages = 1;
      _pageController.text = '1';
    });
    HistoryService.instance.record(
      HistoryCategory.document,
      path.basename(filePath),
      subtitle: filePath,
    );
  }

  /// IDE-style browser with quick places, breadcrumb and a file list.
  /// Used from the landing screen and the reader toolbar.
  Future<void> _browseDocuments() async {
    final selected = await DocumentBrowserDialog.show(
      context,
      extensions: const ['pdf', 'epub', 'txt', 'fb2', 'cbz', 'zip'],
      initialDirectory: _currentFilePath == null
          ? null
          : path.dirname(_currentFilePath!),
    );
    if (selected == null || !mounted) return;
    _openPath(selected);
  }

  Future<void> _openFile() async {
    try {
      // Its own rememberKey: this and the manga-folder picker shared
      // 'document', so the last directory picked for one was offered as
      // the starting point of the other.
      final filePath = await FilePickerService.pickFile(
        context,
        title: 'Open a document',
        extensions: const ['pdf', 'epub', 'txt', 'fb2', 'cbz', 'zip'],
        rememberKey: 'document-file',
      );
      if (filePath == null) return;
      _openPath(filePath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error opening file: $e')));
      }
    }
  }

  Future<void> _openMangaFolder() async {
    try {
      final folderPath = await FilePickerService.pickDirectory(
        context,
        title: 'Pick a manga folder',
        rememberKey: 'document-manga',
      );

      if (folderPath == null) return;

      setState(() {
        _currentFilePath = folderPath;
        _currentFileType = 'folder';
        _currentPage = 1;
        _totalPages = 1;
        _pageController.text = '1';
      });
      HistoryService.instance.record(
        HistoryCategory.document,
        path.basename(folderPath),
        subtitle: folderPath,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error opening folder: $e')));
      }
    }
  }

  void _showPageInfo() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Document Info'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Current page: $_currentPage'),
            Text('Total pages: $_totalPages'),
            if (_currentFileType != null) Text('Format: $_currentFileType'),
            if (_currentFilePath != null) ...[
              const SizedBox(height: 8),
              Text(
                'Path: $_currentFilePath',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

/// Reader landing (nothing open): recents list from history + actions.
class _ReaderLanding extends StatelessWidget {
  final VoidCallback onBrowse;
  final VoidCallback onOpenFile;
  final VoidCallback onOpenManga;

  const _ReaderLanding({
    required this.onBrowse,
    required this.onOpenFile,
    required this.onOpenManga,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final recents = HistoryService.instance.items
        .where((i) => i.category == HistoryCategory.document)
        .take(10)
        .toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.menu_book, size: 48),
              const SizedBox(height: 16),
              FilledButton.icon(
                icon: const Icon(Icons.account_tree_outlined),
                label: const Text('Browse documents'),
                onPressed: onBrowse,
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_open),
                label: const Text('Open file'),
                onPressed: onOpenFile,
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.photo_library),
                label: const Text('Open manga folder'),
                onPressed: onOpenManga,
              ),
              const SizedBox(height: 8),
              Text(
                'Or paste text below to read it',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              if (recents.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text('Recent documents', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: recents.length,
                    itemBuilder: (context, i) {
                      final item = recents[i];
                      final filePath = item.subtitle ?? '';
                      final isFile = filePath.contains('/');
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          isFile ? Icons.insert_drive_file : Icons.notes,
                          size: 20,
                        ),
                        title: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: isFile
                            ? Text(
                                filePath,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              )
                            : null,
                        onTap: isFile
                            ? () => _openRecent(context, filePath)
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static void _openRecent(BuildContext context, String filePath) {
    final ext = filePath.split('.').last.toLowerCase();
    final fileType = switch (ext) {
      'pdf' => 'pdf',
      'epub' => 'epub',
      'fb2' => 'fb2',
      'cbz' || 'zip' => 'manga',
      _ => 'txt',
    };
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            DocumentReaderScreen(filePath: filePath, fileType: fileType),
      ),
    );
  }
}

/// Multiline text reader view: scrollable text with popup-dictionary support.
class _TextReaderView extends StatelessWidget {
  final String initialText;
  final void Function(String text)? onOpened;

  const _TextReaderView({required this.initialText, this.onOpened});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: SelectableText(
        contextMenuBuilder: AppContextMenu.editable,
        initialText,
        style: theme.textTheme.bodyLarge?.copyWith(height: 1.7),
      ),
    );
  }
}
