import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/data/services/anki_connect_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/domain/entities/analyzed_word.dart';
import 'package:lang/domain/entities/anki_note_data.dart';
import 'package:lang/domain/entities/anki_note_types.dart';
import 'package:lang/presentation/providers/analyzer_provider.dart';
import 'package:lang/utils/font_scale.dart';
import 'package:lang/presentation/widgets/app_context_menu.dart';

/// Rich Anki export dialog for a word.
///
/// Fields: word, reading, sentence, secondary definitions, comments,
/// tags, deck, profile. Attachments: clipboard text, clipboard image
/// (or picked image / screenshot file), audio.
///
/// Hotkey: opened with backslash ('\') on selected word from the
/// analyze screen.
Future<void> showAnkiExportDialog(
  BuildContext context,
  AnalyzerProvider provider,
  AnalyzedWord word,
) {
  return showDialog(
    context: context,
    builder: (context) => AnkiExportDialog(provider: provider, word: word),
  );
}

class AnkiExportDialog extends StatefulWidget {
  final AnalyzerProvider provider;
  final AnalyzedWord word;

  const AnkiExportDialog({
    super.key,
    required this.provider,
    required this.word,
  });

  @override
  State<AnkiExportDialog> createState() => _AnkiExportDialogState();
}

class _AnkiExportDialogState extends State<AnkiExportDialog> {
  final _commentsController = TextEditingController();
  final _tagsController = TextEditingController();
  final _sentenceController = TextEditingController();
  final _secondaryController = TextEditingController();

  bool _includeClipboardText = false;
  String _clipboardText = '';
  String? _imagePath;
  String? _audioUrl;
  bool _includeAudio = false;
  bool _saving = false;
  AnkiNoteType? _selectedNoteType;

  /// Model name picked in the quick-change sheet. Anki's own note types
  /// are the source of truth; the local templates only say which model
  /// each type maps to by default.
  String? _pickedModel;
  List<String> _decks = ['Default'];
  late String _selectedDeck;

  /// The Anki profiles and the note types Anki reports, filled by
  /// [refreshFromAnki]. The deck/profile/model pickers used to be the
  /// only places deck detection happened, so the export dialog opened
  /// with a single hardcoded deck and no way to ask Anki.
  List<String> _profiles = [];
  String? _activeProfile;
  List<String> _models = [];
  bool _refreshing = false;

  /// Why the last detection failed, shown next to the deck picker.
  /// AnkiConnect returning nothing used to be an empty catch here, so
  /// the dialog looked like Anki simply had one deck.
  String? _detectError;

  /// The server this dialog exports to: the Yomitan integration's
  /// address when that is enabled, the app's own setting otherwise.
  String get _serverUrl {
    final appState = context.read<AppState>();
    final ankiSettings = appState.yomitanOptions.activeProfile.anki;
    return ankiSettings.enabled
        ? ankiSettings.serverAddress
        : appState.ankiConnectUrl;
  }

  @override
  void initState() {
    super.initState();
    final appState = context.read<AppState>();
    _selectedDeck = appState.ankiDecks.contains(appState.currentAnkiDeck)
        ? appState.currentAnkiDeck
        : (appState.ankiDecks.isNotEmpty
              ? appState.ankiDecks.first
              : 'Default');
    _decks = List.from(appState.ankiDecks);
    if (_decks.isEmpty) _decks = ['Default'];
    _sentenceController.text = widget.word.sentence ?? '';
    _secondaryController.text = _buildSecondaryDefinitions();
    // seed tags from yomitan anki settings
    final ankiSettings = appState.yomitanOptions.activeProfile.anki;
    if (ankiSettings.tags.isNotEmpty) {
      _tagsController.text = ankiSettings.tags;
    }
    _loadClipboard();
    _loadDecks();
  }

  @override
  void dispose() {
    _commentsController.dispose();
    _tagsController.dispose();
    _sentenceController.dispose();
    _secondaryController.dispose();
    super.dispose();
  }

  String _buildSecondaryDefinitions() {
    final w = widget.word;
    final parts = <String>[];
    if (w.ichiMoeDefinitions.isNotEmpty) {
      parts.addAll(w.ichiMoeDefinitions.take(5));
    }
    if (w.localDefinitions.isNotEmpty) {
      for (final d in w.localDefinitions.take(5)) {
        try {
          final g = d['glossary'];
          if (g is List) parts.add(g.join(', '));
        } catch (_) {}
      }
    }
    if (w.mdbgData != null) {
      parts.addAll(w.mdbgData!.definitions.take(5));
    }
    return parts.join('; ');
  }

  Future<void> _loadClipboard() async {
    try {
      final data = await Clipboard.getData('text/plain');
      if (data?.text != null && data!.text!.isNotEmpty) {
        setState(() {
          _clipboardText = data.text!;
          _includeClipboardText = true;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadDecks() async {
    final appState = context.read<AppState>();
    final ankiEnabled =
        appState.ankiConnectEnabled ||
        appState.yomitanOptions.activeProfile.anki.enabled;
    if (!ankiEnabled) return;
    final url = appState.yomitanOptions.activeProfile.anki.enabled
        ? appState.yomitanOptions.activeProfile.anki.serverAddress
        : appState.ankiConnectUrl;
    try {
      final service = AnkiConnectService(url);
      final decks = await service.getDeckNames();
      if (decks.isNotEmpty && mounted) {
        setState(() {
          _decks = decks;
          if (!decks.contains(_selectedDeck)) {
            _selectedDeck = decks.first;
          }
        });
      }
    } catch (e) {
      // a failure here used to be an empty catch, which left the deck
      // list at its hardcoded default and no explanation on screen
      if (mounted) setState(() => _detectError = '$e');
    }
  }

  /// Ask Anki what it currently has: decks, profiles and note types.
  ///
  /// AnkiConnect grants an origin permission on its first answered
  /// call, so a denied or unreachable server is reported instead of
  /// being treated as "Anki has one deck and one note type".
  Future<void> refreshFromAnki() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _detectError = null;
    });
    try {
      final service = AnkiConnectService(_serverUrl);
      // permission first: this is the only action AnkiConnect answers
      // for an origin it has not approved
      await service.requestPermission();
      final results = await Future.wait([
        service.getDeckNames(),
        service.getProfiles(),
        service.getModelNames(),
      ]);
      final decks = results[0];
      final profiles = results[1];
      final models = results[2];
      if (!mounted) return;
      setState(() {
        if (decks.isNotEmpty) {
          _decks = decks;
          if (!decks.contains(_selectedDeck)) _selectedDeck = decks.first;
        }
        _profiles = profiles;
        _models = models;
      });
      // remember the deck so the settings picker agrees
      context.read<AppState>().setAnkiDecks(_decks);
    } on AnkiConnectException catch (e) {
      if (mounted) setState(() => _detectError = e.message);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// Switch the Anki profile and reload what is in it.
  Future<void> _switchProfile(String name) async {
    setState(() => _refreshing = true);
    try {
      final service = AnkiConnectService(_serverUrl);
      await service.loadProfile(name);
      final decks = await service.getDeckNames();
      if (!mounted) return;
      setState(() {
        _activeProfile = name;
        if (decks.isNotEmpty) {
          _decks = decks;
          if (!decks.contains(_selectedDeck)) _selectedDeck = decks.first;
        }
      });
      Navigator.of(context).pop();
    } on AnkiConnectException catch (e) {
      if (mounted) setState(() => _detectError = e.message);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _pickImage() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      dialogTitle: 'Pick clipboard image / screenshot',
    );
    if (result != null && result.files.isNotEmpty) {
      setState(() => _imagePath = result.files.single.path);
    }
  }

  Future<void> _pickAudio() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      dialogTitle: 'Pick audio file (or leave empty for auto audio)',
    );
    if (result != null && result.files.isNotEmpty) {
      setState(() => _audioUrl = result.files.single.path);
    }
  }

  Future<void> _export() async {
    final appState = context.read<AppState>();
    setState(() => _saving = true);

    final w = widget.word;

    // Build note data from the analyzed word + dialog inputs
    final noteData = AnkiNoteData.fromAnalyzedWord(
      w,
      language: appState.learningLanguage,
      hint: _commentsController.text.trim().isNotEmpty
          ? _commentsController.text.trim()
          : null,
      clipboardText: _includeClipboardText && _clipboardText.isNotEmpty
          ? _clipboardText
          : null,
      clipboardImagePath: _imagePath,
      audioPath: _audioUrl,
      selectionText: _sentenceController.text.trim().isNotEmpty
          ? _sentenceController.text.trim()
          : null,
    );

    // Note type: user selection, kanji auto-detect for single kanji
    final noteTypes = appState.ankiNoteTypes;
    final typeConfig = _selectedNoteType != null
        ? noteTypes.byType(_selectedNoteType!)
        : (noteData.type == NoteDataType.kanji
              ? noteTypes.byType(AnkiNoteType.kanji)
              : noteTypes.byType(AnkiNoteType.expression));

    final fields = <String, String>{
      for (final f in typeConfig.fields)
        if (f.name.isNotEmpty)
          f.name: AnkiMarkerRenderer.render(
            f.value,
            noteData,
            markerTemplates: noteTypes.markerTemplates,
          ),
    };

    final tags = _tagsController.text
        .split(RegExp(r'[\s,]+'))
        .where((t) => t.isNotEmpty)
        .toList();

    try {
      final ankiSettings = appState.yomitanOptions.activeProfile.anki;
      final ankiEnabled = appState.ankiConnectEnabled || ankiSettings.enabled;
      if (ankiEnabled) {
        // yomitan anki server address wins when its integration is on
        final serverUrl = ankiSettings.enabled
            ? ankiSettings.serverAddress
            : appState.ankiConnectUrl;
        final service = AnkiConnectService(serverUrl);

        final noteId = await service.addNote(
          deckName: _selectedDeck,
          // a note type picked in the quick-change sheet wins over the
          // local template's default model
          modelName: _pickedModel ?? typeConfig.model,
          fields: fields,
          tags: tags,
          audio: (_includeAudio && _audioUrl != null && _audioUrl!.isNotEmpty)
              ? {
                  'path': _audioUrl!,
                  'filename': 'audio_${w.word}',
                  'fields': [typeConfig.fields.first.name],
                }
              : null,
          picture: _imagePath != null
              ? {
                  'path': _imagePath!,
                  'filename': 'img_${w.word}.png',
                  'fields': [
                    typeConfig.field('Picture').name.isNotEmpty
                        ? typeConfig.field('Picture').name
                        : typeConfig.fields.first.name,
                  ],
                }
              : null,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                noteId != null
                    ? 'Added to Anki deck $_selectedDeck'
                    : 'Word already exists in deck',
              ),
            ),
          );
        }
        if (noteId != null) {
          HistoryService.instance.record(
            HistoryCategory.anki,
            w.word,
            subtitle: _selectedDeck,
          );
        }
        // suspend new cards when configured
        if (ankiSettings.suspendNewCards && noteId != null) {
          try {
            await service.suspendCard(noteId);
          } catch (_) {}
        }
        // optional force sync
        if (ankiSettings.forceSyncOnAddingCard) {
          await service.forceSync();
        }
      } else {
        // AnkiConnect disabled: save to local Anki words list
        appState.addAnkiWord(w.word);
        HistoryService.instance.record(
          HistoryCategory.anki,
          w.word,
          subtitle: 'local',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Saved to local Anki word list (AnkiConnect disabled)',
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Anki export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
      if (mounted) Navigator.of(context).pop();
    }
  }

  /// One sheet that changes deck, profile and note type in a single tap.
  ///
  /// The three used to live in different places: the deck in this
  /// dialog, the note type here too but populated from local templates
  /// only, and the profile nowhere. Decks and note types are
  /// per-profile in Anki, so switching a profile reloads them.
  Future<void> _showQuickChange() async {
    await refreshFromAnki();
    if (!mounted) return;
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => AlertDialog(
          title: const Text('Quick change'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_detectError != null) ...[
                    Text(
                      _detectError!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    'Deck',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: fs(ctx, 12),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final d in _decks)
                        ChoiceChip(
                          label: Text(d),
                          selected: d == _selectedDeck,
                          onSelected: (_) {
                            setState(() => _selectedDeck = d);
                            context.read<AppState>().setCurrentAnkiDeck(d);
                            setSheetState(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Anki profile',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: fs(ctx, 12),
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (_profiles.isEmpty)
                    Text(
                      'None reported',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: fs(ctx, 12),
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in _profiles)
                          ChoiceChip(
                            label: Text(p),
                            selected: p == _activeProfile,
                            onSelected: (_) => _switchProfile(p),
                          ),
                      ],
                    ),
                  const SizedBox(height: 16),
                  Text(
                    'Note type',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: fs(ctx, 12),
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (_models.isEmpty)
                    Text(
                      'None reported',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: fs(ctx, 12),
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in _models)
                          ChoiceChip(
                            label: Text(m),
                            selected: m == _noteTypeModel(),
                            onSelected: (_) {
                              setState(() {
                                _selectedNoteType = null;
                                _pickedModel = m;
                              });
                              setSheetState(() {});
                            },
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }

  /// The model the current note type resolves to.
  String _noteTypeModel() {
    final picked = _pickedModel;
    if (picked != null) return picked;
    final typeConfig = context.read<AppState>().ankiNoteTypes;
    return typeConfig
        .byType(
          _selectedNoteType ??
              AnkiNoteType.expression,
        )
        .model;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final w = widget.word;

    return AlertDialog(
      title: Text('Export to Anki: ${w.word}'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // word + reading row
              Row(
                children: [
                  Text(
                    w.word,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (w.reading != null && w.reading!.isNotEmpty)
                    Text(w.reading!, style: TextStyle(color: theme.hintColor)),
                ],
              ),
              const SizedBox(height: 12),

              _sectionLabel('Note type'),
              DropdownButtonFormField<AnkiNoteType>(
                initialValue: _selectedNoteType,
                hint: const Text('Auto (kanji detection)'),
                items: const [
                  DropdownMenuItem(
                    value: AnkiNoteType.expression,
                    child: Text('Expression (term)'),
                  ),
                  DropdownMenuItem(
                    value: AnkiNoteType.reading,
                    child: Text('Reading'),
                  ),
                  DropdownMenuItem(
                    value: AnkiNoteType.kanji,
                    child: Text('Kanji'),
                  ),
                  DropdownMenuItem(
                    value: AnkiNoteType.name,
                    child: Text('Name'),
                  ),
                ],
                onChanged: (v) {
                  setState(() => _selectedNoteType = v);
                  if (v != null) {
                    // default deck follows the note type config
                    final cfg = context.read<AppState>().ankiNoteTypes.byType(
                      v,
                    );
                    if (cfg.deck.isNotEmpty) {
                      setState(() => _selectedDeck = cfg.deck);
                    }
                  }
                },
              ),
              const SizedBox(height: 12),

              _sectionLabel('Deck'),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedDeck,
                      items: _decks
                          .map(
                            (d) => DropdownMenuItem(value: d, child: Text(d)),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => _selectedDeck = v);
                        // keep the app's own deck setting in step, so
                        // the settings picker and later exports agree
                        context.read<AppState>().setCurrentAnkiDeck(v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  // one button for all three: deck, profile and note
                  // type, fetched from Anki, without leaving the dialog
                  IconButton(
                    icon: _refreshing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.swap_horiz, size: 20),
                    tooltip: 'Quick change deck, profile or note type',
                    onPressed: _refreshing ? null : _showQuickChange,
                  ),
                ],
              ),
              if (_detectError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _detectError!,
                  style: TextStyle(
                    color: theme.colorScheme.error,
                    fontSize: fs(context, 11),
                  ),
                ),
              ],
              const SizedBox(height: 12),

              _sectionLabel('Profile'),
              Text(
                _activeProfile == null
                    ? 'Current: ${context.read<AppState>().currentProfile}'
                    : 'Anki profile: $_activeProfile',
                style: TextStyle(
                  color: theme.hintColor,
                  fontSize: fs(context, 13),
                ),
              ),
              const SizedBox(height: 12),

              _sectionLabel('Sentence'),
              TextField(
                contextMenuBuilder: AppContextMenu.editable,
                controller: _sentenceController,
                maxLines: 2,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),

              _sectionLabel('Secondary definitions'),
              TextField(
                contextMenuBuilder: AppContextMenu.editable,
                controller: _secondaryController,
                maxLines: 3,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                  hintText: 'Auto-filled from dictionaries',
                ),
              ),
              const SizedBox(height: 12),

              _sectionLabel('Comments'),
              TextField(
                contextMenuBuilder: AppContextMenu.editable,
                controller: _commentsController,
                maxLines: 2,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),

              _sectionLabel('Tags (space or comma separated)'),
              TextField(
                contextMenuBuilder: AppContextMenu.editable,
                controller: _tagsController,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                  hintText: 'e.g. jlpt-n5 verb',
                ),
              ),
              const SizedBox(height: 12),

              // Attachments
              _sectionLabel('Attachments'),
              if (_clipboardText.isNotEmpty)
                CheckboxListTile(
                  dense: true,
                  title: const Text('Include clipboard text'),
                  subtitle: Text(
                    _clipboardText.length > 80
                        ? '${_clipboardText.substring(0, 80)}...'
                        : _clipboardText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: _includeClipboardText,
                  onChanged: (v) =>
                      setState(() => _includeClipboardText = v ?? false),
                ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.image),
                title: Text(
                  _imagePath != null
                      ? 'Image: ${_imagePath!.split('/').last}'
                      : 'Attach clipboard image / screenshot',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.attach_file),
                      tooltip: 'Pick image file',
                      onPressed: _pickImage,
                    ),
                    if (_imagePath != null)
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Remove image',
                        onPressed: () => setState(() => _imagePath = null),
                      ),
                  ],
                ),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Attach audio'),
                subtitle: Text(
                  _audioUrl != null
                      ? _audioUrl!.split('/').last
                      : 'Auto-fetch audio on export (or pick file)',
                ),
                value: _includeAudio,
                onChanged: (v) async {
                  if (v && _audioUrl == null) {
                    await _pickAudio();
                  }
                  setState(() => _includeAudio = v);
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _export,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Export'),
        ),
      ],
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: fs(context, 12),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
