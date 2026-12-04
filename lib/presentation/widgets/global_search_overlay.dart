import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:lang/data/services/dictionary/yomichan_service.dart';
import 'package:lang/domain/entities/dictionary.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/screens/search_screen.dart';
import 'package:lang/utils/font_scale.dart';

/// Default list capacity for global search results.
const int _maxResults = 60;

/// One row in the global-search result list.
class GlobalSearchHit {
  const GlobalSearchHit({
    required this.term,
    required this.reading,
    required this.dictionary,
    required this.definitions,
  });

  factory GlobalSearchHit.fromEntry(
    DictionaryEntry entry,
    String? dictionaryName,
  ) => GlobalSearchHit(
    term: entry.term,
    reading: entry.reading,
    dictionary: dictionaryName,
    definitions: entry.definitions,
  );

  final String term;
  final String reading;
  final String? dictionary;
  final List<String> definitions;

  @override
  bool operator ==(Object other) =>
      other is GlobalSearchHit &&
      other.term == term &&
      other.reading == reading &&
      other.dictionary == dictionary &&
      other.definitions.length == definitions.length;

  @override
  int get hashCode => Object.hash(term, reading, dictionary, definitions);

  /// The term the existing handoff into the search screen carries.
  String get lookupTerm => term;
}

/// Screen-wide search: an overlay one open source can drive (top-bar
/// button, hotkey, IPC) that looks words up across every installed
/// dictionary and jumps straight to the hit.
///
/// The lookup runs against [YomichanService] directly rather than
/// [AnalyzerProvider.searchWord] so no screen's local state — the word
/// grid, analysis, OCR panel — is disturbed by looking something up
/// from the top bar.
class GlobalSearchOverlay extends StatefulWidget {
  const GlobalSearchOverlay({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  State<GlobalSearchOverlay> createState() => _GlobalSearchOverlayState();
}

class _GlobalSearchOverlayState extends State<GlobalSearchOverlay> {
  /// Delay before a keystroke triggers a lookup. Keeps every
  /// dictionary prefix from being queried while the user is still
  /// typing, without needing a submit press.
  static const _debounce = Duration(milliseconds: 250);

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounceTimer;

  List<GlobalSearchHit> _hits = const [];
  bool _searching = false;
  String _error = '';

  /// Guards against out-of-order responses when the query changes
  /// mid-lookup.
  int _generation = 0;

  YomichanService get _yomichan => context.read<AnalyzerProvider>().yomichan;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounceTimer?.cancel();
    if (value.trim().isEmpty) {
      _search('');
      return;
    }
    _debounceTimer = Timer(_debounce, () => _search(value));
  }

  Future<void> _search(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty) {
      _generation++;
      setState(() {
        _hits = const [];
        _searching = false;
        _error = '';
      });
      return;
    }

    final generation = ++_generation;
    setState(() => _searching = true);

    try {
      final results = await _yomichan.searchEntries(query);
      final hits = <GlobalSearchHit>[];
      final seen = <String>{};
      for (final result in results) {
        if (!seen.add(result.entry.term)) continue;
        hits.add(
          GlobalSearchHit.fromEntry(result.entry, result.dictionary?.title),
        );
        if (hits.length >= _maxResults) break;
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _hits = hits;
        _searching = false;
        _error = '';
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _hits = const [];
        _searching = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final hasText = _controller.text.isNotEmpty;

    return Scaffold(
      backgroundColor: Colors.black54,
      body: SafeArea(
        child: Center(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 24),
            constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
            decoration: BoxDecoration(
              color: theme.scaffoldBackgroundColor,
              borderRadius: BorderRadius.circular(16),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    style: TextStyle(fontSize: fs(context, 16)),
                    decoration: InputDecoration(
                      hintText: l10n.searchHint,
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_searching)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          else if (hasText)
                            IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: l10n.cancel,
                              onPressed: () {
                                _debounceTimer?.cancel();
                                _controller.clear();
                                _search('');
                              },
                            ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            tooltip: l10n.cancel,
                            onPressed: widget.onClose,
                          ),
                        ],
                      ),
                    ),
                    onSubmitted: _search,
                    onChanged: _onQueryChanged,
                  ),
                ),
                Flexible(
                  child: _error.isNotEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _error,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: theme.colorScheme.error,
                                fontSize: fs(context, 13),
                              ),
                            ),
                          ),
                        )
                      : _hits.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              hasText
                                  ? l10n.globalSearchNoResults
                                  : l10n.globalSearchPrompt,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.5,
                                ),
                                fontSize: fs(context, 14),
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 12),
                          itemCount: _hits.length,
                          itemBuilder: (context, index) =>
                              _buildHit(context, _hits[index], theme),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHit(BuildContext context, GlobalSearchHit hit, ThemeData theme) {
    return Material(
      // ListTile paints its background and ink splashes on the nearest
      // Material ancestor; the panel's own DecoratedBox would hide
      // them, so each row carries its own Material.
      color: Colors.transparent,
      child: ListTile(
        dense: true,
        title: Text(
          hit.reading.isEmpty ? hit.term : '${hit.term}  (${hit.reading})',
          style: TextStyle(fontSize: fs(context, 15)),
        ),
        subtitle: hit.definitions.isEmpty
            ? null
            : Text(
                hit.definitions.join('\n'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: fs(context, 12),
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
        trailing: hit.dictionary == null || hit.dictionary!.isEmpty
            ? null
            : Text(
                hit.dictionary!,
                style: TextStyle(
                  fontSize: fs(context, 11),
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
        onTap: () => _openInSearchScreen(context, hit),
      ),
    );
  }

  /// Hand the query to the search screen, which consumes it in
  /// [SearchScreen.pendingQuery] exactly as an in-app "search on search
  /// screen" action does.
  void _openInSearchScreen(BuildContext context, GlobalSearchHit hit) {
    SearchScreen.pendingQuery = hit.lookupTerm;
    widget.onClose();
    if (!context.mounted) return;
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen()));
  }
}
