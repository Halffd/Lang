import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/screens/document_reader_screen.dart';
import 'package:lang/presentation/screens/reader/browser_tab.dart';

/// Reader hub: documents (pdf/epub/txt/cbz/manga) and the browser.
///
/// It used to also host the clipboard monitor and WhisperSubs, neither
/// of which is reading material: the clipboard is activity history and
/// lives on the history screen, WhisperSubs belongs with the other
/// speech tooling.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    // Other screens can ask the reader to switch to a tab (the browser
    // opens a link, the video tab hands over). The AppState reference is
    // saved because dispose() can no longer look up ancestors.
    _appState = context.read<AppState>();
    _tabRequestListener = () {
      final index = _appState!.readerTabRequest.value;
      if (index != null && index >= 0 && index < _tabController.length) {
        _appState!.readerTabRequest.value = null;
        _tabController.animateTo(index);
      }
    };
    _appState!.readerTabRequest.addListener(_tabRequestListener!);
  }

  AppState? _appState;
  void Function()? _tabRequestListener;

  @override
  void dispose() {
    if (_tabRequestListener != null) {
      _appState?.readerTabRequest.removeListener(_tabRequestListener!);
    }
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.readerTitle),
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(
              icon: const Icon(Icons.menu_book, size: 18),
              text: l10n.readerTabDocuments,
            ),
            Tab(
              icon: const Icon(Icons.public, size: 18),
              text: l10n.readerTabBrowser,
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: const [DocumentReaderScreen(), BrowserTab()],
      ),
    );
  }
}
