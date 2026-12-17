import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/presentation/widgets/anki_export_dialog.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/utils/pinyin_util.dart';
import 'package:lang/presentation/widgets/themed_html.dart';
import 'package:lang/utils/font_scale.dart';
import 'package:lang/presentation/widgets/structured_definition.dart';

/// Full-page word detail route: the same content as the bottom sheet,
/// for when the user wants the whole screen (deep-linkable as /word/:id).
class WordDetailScreen extends StatelessWidget {
  final AnalyzedWord word;
  final AnalyzerProvider provider;

  const WordDetailScreen({
    super.key,
    required this.word,
    required this.provider,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(word.word),
        actions: [
          IconButton(
            icon: const Icon(Icons.volume_up),
            onPressed: () => provider.playAudio(word.word),
          ),
          Consumer<AppState>(
            builder: (context, appState, _) {
              if (!appState.ankiConnectEnabled) {
                return const SizedBox.shrink();
              }
              return IconButton(
                icon: const Icon(Icons.auto_stories),
                tooltip: 'Send to Anki',
                onPressed: () => showAnkiExportDialog(context, provider, word),
              );
            },
          ),
        ],
      ),
      body: WordDetailView(word: word, provider: provider),
    );
  }
}

class WordDetailSheet extends StatelessWidget {
  final AnalyzedWord word;
  final AnalyzerProvider provider;

  const WordDetailSheet({
    super.key,
    required this.word,
    required this.provider,
  });

  static void show(
    BuildContext context,
    AnalyzerProvider provider,
    AnalyzedWord word, {
    bool allowFullScreen = true,
  }) {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) => Stack(
          children: [
            WordDetailSheet(word: word, provider: provider),
            // full-page escape hatch: top-right button pushes the route
            if (allowFullScreen)
              Positioned(
                right: 12,
                top: 8,
                child: IconButton(
                  icon: const Icon(Icons.open_in_full, size: 18),
                  tooltip: 'Open full page',
                  onPressed: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            WordDetailScreen(word: word, provider: provider),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return WordDetailView(word: word, provider: provider);
  }
}

/// The word-detail content itself — shared by the bottom sheet and the
/// full-page [WordDetailScreen] route.
class WordDetailView extends StatefulWidget {
  final AnalyzedWord word;
  final AnalyzerProvider provider;

  const WordDetailView({super.key, required this.word, required this.provider});

  @override
  State<WordDetailView> createState() => _WordDetailViewState();
}

class _WordDetailViewState extends State<WordDetailView> {
  AnalyzedWord get word => widget.word;

  /// Normalizes a `glossary` cell: a JSON-encoded String (the shape
  /// written by lookup_service / remote_fallback_service /
  /// analyzer_provider / dictionary_local_data_source) or an already
  /// decoded List (anki_note_data). Anything else yields an empty list
  /// rather than throwing — a word card must render for every row.
  List<String> _decodeGlossary(Object? raw) {
    if (raw is List) return raw.whereType<String>().toList(growable: false);
    if (raw is! String) return const <String>[];
    try {
      final decoded = json.decode(raw);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList(growable: false);
      }
      return <String>[decoded.toString()];
    } on FormatException {
      return const <String>[];
    }
  }

  AnalyzerProvider get provider => widget.provider;

  // Per-word show/hide switches for the optional metadata. The card's
  // detail view is opened per word, so these live with the view.
  bool _showEtymology = true;
  bool _showType = true;
  bool _showRadicals = true;
  bool _showOriginalDefinition = true;

  String get _currentLanguage => provider.currentLanguage;

  @override
  Widget build(BuildContext context) {
    final aiProvider = Provider.of<AiProvider>(context);
    final theme = Theme.of(context);
    final freq = word.frequency;
    final sentence = word.sentence;
    final moeDefs = word.ichiMoeDefinitions;
    final wikiHtml = word.wiktionaryHtml;
    final wikiDefs = word.wiktionaryDefinitions;
    final kanjis = word.kanjiList;
    final locals = word.localDefinitions;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: theme.colorScheme.outline.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          if (PinyinUtil.isChinese(word.word) &&
              word.reading == null &&
              provider.currentLanguage == 'zh')
            Padding(
              padding: const EdgeInsets.only(top: 4.0, bottom: 8.0),
              child: Text(
                PinyinUtil.getPinyin(word.word) ?? '',
                style: TextStyle(
                  fontSize: fs(context, 14, 'words'),
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                word.word,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.volume_up),
                    onPressed: () => provider.playAudio(word.word),
                  ),
                  Consumer<AppState>(
                    builder: (context, appState, _) {
                      if (!appState.ankiConnectEnabled) {
                        return const SizedBox.shrink();
                      }
                      return IconButton(
                        icon: const Icon(Icons.auto_stories),
                        tooltip: 'Send to Anki',
                        onPressed: () =>
                            showAnkiExportDialog(context, provider, word),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
          Text(
            AppLocalizations.of(context)!.frequency(freq ?? 0),
            style: TextStyle(color: _getFreqColor(freq ?? 0)),
          ),
          const SizedBox(height: 20),
          if (aiProvider.isConfigured) ...[
            // A small icon action, not a section: the AI breakdown is
            // an optional extra, and the affordance disappears entirely
            // when no provider key is configured.
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  aiProvider.runBreakdown(word.word);
                  Navigator.pop(
                    context,
                  ); // Close sheet to show result in AI tab
                  // Optionally switch tab? For now user can just tap tab
                },
                icon: const Icon(Icons.auto_awesome, size: 16),
                label: Text(
                  AppLocalizations.of(context)!.runAiBreakdown,
                  style: TextStyle(fontSize: fs(context, 12, 'ui')),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (sentence != null) ...[
            _SectionHeader(
              icon: Icons.short_text,
              title: AppLocalizations.of(context)!.context,
              color: theme.colorScheme.secondary,
            ),
            SelectableText(
              sentence,
              style: TextStyle(
                fontStyle: FontStyle.italic,
                fontSize: fs(context, 16, 'sentences'),
              ),
            ),
            const SizedBox(height: 20),
          ],
          if (locals.isNotEmpty) ...[
            _SectionHeader(
              icon: Icons.storage,
              title: AppLocalizations.of(context)!.localDictionary,
              color: theme.colorScheme.primary,
            ),
            ...locals.map((entry) {
              // Entries are raw `Map<String, dynamic>` rows and producers
              // disagree on shape: some store `glossary` as a JSON-encoded
              // String (jsonEncode([definition])), others as a real List.
              // Accept both, never crash, never silently drop a list.
              final glossary = _decodeGlossary(entry['glossary']);
              final String reading = (entry['reading'] as String?) ?? word.word;
              final String displayReading =
                  _currentLanguage == 'zh' && reading != word.word
                  ? '$reading (${word.word})'
                  : reading;
              return Padding(
                padding: const EdgeInsets.only(bottom: 12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      AppLocalizations.of(context)!.reading(displayReading),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SelectableText(glossary.join(', ')),
                  ],
                ),
              );
            }),
            const SizedBox(height: 20),
          ],
          if (moeDefs.isNotEmpty) ...[
            _SectionHeader(
              icon: Icons.menu_book,
              title: AppLocalizations.of(context)!.ichiMoe,
              color: theme.colorScheme.primary,
            ),
            ...moeDefs.map(
              (def) => Padding(
                padding: const EdgeInsets.only(bottom: 4.0),
                child: StructuredDefinition(definition: def, fontSize: 13),
              ),
            ),
            const SizedBox(height: 20),
          ],
          if (kanjis.isNotEmpty) ...[
            _SectionHeader(
              icon: Icons.grid_view,
              title: AppLocalizations.of(context)!.kanjiBreakdown,
              color: theme.colorScheme.secondary,
            ),
            // Per-word metadata switches. A reader who only wants the
            // definition can hide the etymology/radical blocks without
            // changing a global setting.
            if (word.kanjipediaData.values.any((v) => v.isNotEmpty))
              Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    FilterChip(
                      label: const Text('Etymology'),
                      selected: _showEtymology,
                      onSelected: (value) =>
                          setState(() => _showEtymology = value),
                    ),
                    FilterChip(
                      label: const Text('Type'),
                      selected: _showType,
                      onSelected: (value) => setState(() => _showType = value),
                    ),
                    FilterChip(
                      label: const Text('Radicals'),
                      selected: _showRadicals,
                      onSelected: (value) =>
                          setState(() => _showRadicals = value),
                    ),
                    FilterChip(
                      label: const Text('Original definition'),
                      selected: _showOriginalDefinition,
                      onSelected: (value) =>
                          setState(() => _showOriginalDefinition = value),
                    ),
                  ],
                ),
              ),
            ...kanjis.map((k) {
              final details = word.kanjiDetails[k];
              final kjp = word.kanjipediaData[k];
              if (details == null && kjp == null) {
                return const SizedBox.shrink();
              }
              final type = _kanjiType(details, kjp);
              final radical = kjp?['radical'];
              final radicalNumber = kjp?['radicalNumber'];
              return Padding(
                padding: const EdgeInsets.only(bottom: 12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (details != null) ...[
                      SelectableText(
                        '$k: ${(details['meanings'] as List).take(3).join(", ")}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      SelectableText(
                        AppLocalizations.of(context)!.readings(
                          [
                            ...(details['kun_readings'] as List),
                            ...(details['on_readings'] as List),
                          ].join(", "),
                        ),
                        style: TextStyle(
                          fontSize: fs(context, 12, 'kanji'),
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.7,
                          ),
                        ),
                      ),
                    ],
                    if (_showType && type != null)
                      SelectableText(
                        '${_currentLanguage == 'zh' ? 'Hanzi' : 'Kanji'}'
                        ' · $type',
                        style: TextStyle(
                          fontSize: fs(context, 12, 'kanji'),
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    if (_showRadicals && radical != null)
                      SelectableText(
                        'Radical: $radical'
                        '${radicalNumber == null ? '' : ' ($radicalNumber)'}'
                        '${kjp?['strokes'] == null ? '' : ' · ${kjp!['strokes']}'}',
                        style: TextStyle(fontSize: fs(context, 12, 'kanji')),
                      ),
                    if (kjp != null) ...[
                      const SizedBox(height: 4),
                      if (_showEtymology && kjp['origin'] != null)
                        ThemedHtml(
                          '<b>${AppLocalizations.of(context)!.origin}:</b> ${kjp['origin']!}',
                          fontSize: 12,
                        ),
                      if (_showOriginalDefinition && kjp['meaning'] != null)
                        ThemedHtml(
                          '<b>Original definition:</b> ${kjp['meaning']!}',
                          fontSize: 12,
                        ),
                      if (kjp['compounds'] != null)
                        ThemedHtml(
                          '<b>Compounds:</b> ${kjp['compounds']!}',
                          fontSize: 12,
                        ),
                    ],
                  ],
                ),
              );
            }),
            const SizedBox(height: 20),
          ],
          if (word.nestedEntries.isNotEmpty) ...[
            const SizedBox(height: 12),
            _SectionHeader(
              icon: Icons.account_tree,
              title: 'Words in definition',
              color: theme.colorScheme.tertiary,
            ),
            const SizedBox(height: 6),
            ...word.nestedEntries.map(
              (nested) => _NestedWordTile(
                word: nested,
                onLookup: () => provider.searchWord(nested.word),
              ),
            ),
          ],
          if (wikiHtml != null || wikiDefs.isNotEmpty) ...[
            _SectionHeader(
              icon: Icons.public,
              title: AppLocalizations.of(context)!.wiktionary,
              color: theme.colorScheme.tertiary,
            ),
            if (wikiHtml != null) ThemedHtml(wikiHtml, fontSize: 14),
            if (wikiDefs.isNotEmpty)
              ...wikiDefs.map(
                (definition) => Padding(
                  padding: const EdgeInsets.only(bottom: 4.0),
                  child: StructuredDefinition(
                    definition: definition,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// Character type label from kanjipedia (常用漢字 / 教育漢字 / grade)
  /// and kanjiapi (school grade, JLPT level).
  String? _kanjiType(Map<String, dynamic>? details, Map<String, String>? kjp) {
    final parts = <String>[];
    final kpType = kjp?['type'];
    if (kpType != null && kpType.isNotEmpty) parts.add(kpType);
    final grade = details?['grade'];
    if (grade is int) parts.add('grade $grade');
    final jlpt = details?['jlpt'];
    if (jlpt is int) parts.add('JLPT N$jlpt');
    if (parts.isEmpty && _currentLanguage == 'zh') return 'Chinese character';
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  Color _getFreqColor(int freq) {
    if (freq <= 1000) return Colors.green;
    if (freq <= 5000) return Colors.lightGreen;
    if (freq <= 15000) return Colors.amber;
    return Colors.orange;
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color color;
  const _SectionHeader({
    required this.icon,
    required this.title,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: color,
              fontSize: fs(context, 16, 'headers'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Nested dictionary word found inside a definition (recursive
/// lookup). Expandable: reveals the nested word's own definitions
/// and any second-level nesting.
class _NestedWordTile extends StatelessWidget {
  final AnalyzedWord word;
  final VoidCallback onLookup;

  const _NestedWordTile({required this.word, required this.onLookup});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colorScheme.tertiary, width: 3),
        ),
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          dense: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 10),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 10, 8),
          title: Row(
            children: [
              Flexible(
                child: SelectableText(
                  word.word,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (word.reading?.isNotEmpty == true) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: SelectableText(
                    word.reading!,
                    style: TextStyle(
                      fontSize: fs(context, 12, 'words'),
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (word.nestedEntries.isNotEmpty)
                Badge(
                  label: Text('${word.nestedEntries.length}'),
                  smallSize: 14,
                ),
            ],
          ),
          children: [
            for (final def in word.ichiMoeDefinitions.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: StructuredDefinition(definition: def, fontSize: 12),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onLookup,
                icon: const Icon(Icons.search, size: 16),
                label: const Text('Look up'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  textStyle: TextStyle(fontSize: fs(context, 12)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
