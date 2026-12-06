import 'package:lang/presentation/providers/user_profile_provider.dart';
import 'package:lang/presentation/widgets/user_badge.dart';
import 'package:flutter/material.dart';
import 'package:lang/core/services/full_backup_service.dart';
import 'package:lang/core/services/dictionary_bundle_service.dart';
import 'package:lang/core/services/file_picker_service.dart';
import 'package:lang/presentation/screens/settings/settings_tree.dart';
import 'package:lang/data/services/yomitan_dictionary_collection_service.dart';
import 'package:lang/core/services/cloud_sync_service.dart';
import 'package:lang/data/services/dictionary/yomichan_service.dart';
import 'package:lang/database/database_manager.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:io';
import 'package:provider/provider.dart';
import 'package:lang/data/services/anki_connect_service.dart';
import 'package:lang/core/services/whisper_subs_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/domain/entities/font_zoom.dart';
import 'package:lang/domain/entities/translation_model.dart';
import 'package:lang/data/repositories/translation_service.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/screens/dictionary_list_screen.dart';
import 'package:lang/presentation/screens/yomitan_settings_screen.dart';
import 'package:lang/presentation/screens/import_screen.dart';
import 'package:lang/presentation/providers/supabase_provider.dart';
import 'package:lang/presentation/providers/user_data_provider.dart';
import 'package:lang/core/services/history_service.dart';
import 'package:lang/utils/screen_size.dart';
import 'package:lang/utils/font_scale.dart';
import 'package:lang/presentation/nav_destinations.dart';
import 'package:lang/presentation/widgets/clipboard_settings.dart';
import 'package:lang/presentation/widgets/live_ocr_settings.dart';
import 'package:lang/presentation/widgets/screenshot_path_settings.dart';
import 'package:lang/presentation/widgets/popup_dictionary_settings.dart';
import 'package:lang/presentation/widgets/app_context_menu.dart';

/// Short user-id label for the cloud-sync status row. Never throws on
/// short/malformed IDs (a raw substring(0, 8) crashed the build).
String formatShortUserId(String? id) {
  if (id == null || id.isEmpty) return 'unknown';
  return id.length <= 8 ? id : '${id.substring(0, 8)}…';
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Scrolls the section list, so the sidebar can jump to a section.
  final ScrollController _scrollController = ScrollController();

  /// Section the sidebar last jumped to, so it stays highlighted.
  String? _selectedSection;

  /// The sections of this screen, grouped for the tree sidebar.
  static const List<SettingsTreeGroup> _tree = [
    SettingsTreeGroup(
      id: 'general',
      label: 'General',
      icon: Icons.tune,
      sections: [
        SettingsTreeNode(
          id: 'storage',
          label: 'Storage and backup',
          icon: Icons.storage,
        ),
        SettingsTreeNode(id: 'profile', label: 'Profile', icon: Icons.person),
        SettingsTreeNode(
          id: 'language',
          label: 'Language',
          icon: Icons.translate,
        ),
        SettingsTreeNode(
          id: 'hotkeys',
          label: 'Global hotkeys',
          icon: Icons.keyboard,
        ),
      ],
    ),
    SettingsTreeGroup(
      id: 'display',
      label: 'Display and input',
      icon: Icons.palette,
      sections: [
        SettingsTreeNode(
          id: 'ui',
          label: 'UI and navigation',
          icon: Icons.dashboard,
        ),
        SettingsTreeNode(id: 'search', label: 'Search', icon: Icons.search),
        SettingsTreeNode(id: 'fonts', label: 'Fonts', icon: Icons.text_fields),
        SettingsTreeNode(
          id: 'advanced',
          label: 'Advanced',
          icon: Icons.settings_suggest,
        ),
      ],
    ),
    SettingsTreeGroup(
      id: 'dictionaries',
      label: 'Dictionaries',
      icon: Icons.menu_book,
      sections: [
        SettingsTreeNode(
          id: 'yomitan',
          label: 'Popup and Yomitan settings',
          icon: Icons.tune,
        ),
        SettingsTreeNode(
          id: 'dictionaries',
          label: 'Manage and import/export',
          icon: Icons.library_books,
        ),
      ],
    ),
    SettingsTreeGroup(
      id: 'layout',
      label: 'Layout',
      icon: Icons.view_compact,
      sections: [
        SettingsTreeNode(
          id: 'layout',
          label: 'Layout and cloud sync',
          icon: Icons.cloud_sync,
        ),
      ],
    ),
  ];

  /// The header text of section [id], used to find it in the tree.
  /// A section with no header of its own (a card with a title inside)
  /// falls back to the nearest one.
  String? _headerTextFor(String id) {
    final l10n = AppLocalizations.of(context)!;
    return switch (id) {
      'storage' => l10n.generalSettings,
      'profile' => l10n.generalSettings,
      'language' => l10n.generalSettings,
      'hotkeys' => l10n.globalHotkeys,
      'ui' => l10n.uiAndNavigation,
      'search' => l10n.searchSettings,
      'fonts' => l10n.uiAndNavigation,
      'advanced' => l10n.advancedSettings,
      'yomitan' => l10n.dictionaries,
      'dictionaries' => l10n.dictionaries,
      'layout' => l10n.advancedSettings,
      _ => null,
    };
  }

  /// Scroll the section whose header reads [headerText] into view.
  /// Found by walking the element tree, so the screen's own structure
  /// does not need keys on every section.
  void _jumpTo(String id) {
    if (mounted) setState(() => _selectedSection = id);
    final header = _headerTextFor(id);
    if (header == null) return;
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      final widget = element.widget;
      if (widget is Text && widget.data == header) {
        found = element;
        return;
      }
      element.visitChildren(visit);
    }

    visit(context as Element);
    final target = found;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      alignment: 0.02,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// The global hotkeys, as (action, shortcut) pairs. These are
  /// registered by [DesktopIPCService] on the desktop platforms.
  static const List<(String, String)> _globalHotkeys = [
    ('Show Study', 'Ctrl+Shift+S'),
    ('Open Reader', 'Ctrl+Shift+B'),
    ('Toggle window', 'Ctrl+Shift+L'),
    ('Clipboard manager', 'Ctrl+Shift+V'),
    ('OCR the last image', 'Ctrl+Shift+O'),
    ('Screenshot: full screen', 'Ctrl+Shift+Print Screen'),
    ('Screenshot: monitor', 'Ctrl+Print Screen'),
    ('Screenshot: window', 'Shift+Print Screen'),
    ('Screenshot: region', 'Alt+Print Screen'),
    ('Screenshot: repeat last region', 'Alt+Shift+Print Screen'),
    ('Toggle automatic screenshots', 'Ctrl+Alt+Print Screen'),
  ];

  String _getLanguageName(BuildContext context, String code) {
    final localizations = AppLocalizations.of(context)!;
    switch (code) {
      case 'ja':
        return localizations.japanese;
      case 'zh':
        return localizations.chinese;
      case 'ko':
        return localizations.korean;
      case 'en':
        return localizations.english;
      case 'fr':
        return localizations.french;
      case 'es':
        return localizations.spanish;
      case 'de':
        return localizations.german;
      case 'it':
        return localizations.italian;
      case 'pt':
        return localizations.portuguese;
      case 'ru':
        return localizations.russian;
      case 'ar':
        return localizations.arabic;
      case 'hi':
        return localizations.hindi;
      case 'af':
        return localizations.afrikaans;
      case 'bg':
        return localizations.bulgarian;
      case 'ca':
        return localizations.catalan;
      case 'hr':
        return localizations.croatian;
      case 'cs':
        return localizations.czech;
      case 'da':
        return localizations.danish;
      case 'nl':
        return localizations.dutch;
      case 'et':
        return localizations.estonian;
      case 'tl':
        return localizations.filipino;
      case 'fi':
        return localizations.finnish;
      case 'el':
        return localizations.greek;
      case 'iw':
        return localizations.hebrew;
      case 'hu':
        return localizations.hungarian;
      case 'id':
        return localizations.indonesian;
      case 'lv':
        return localizations.latvian;
      case 'lt':
        return localizations.lithuanian;
      case 'no':
        return localizations.norwegian;
      case 'pl':
        return localizations.polish;
      case 'ro':
        return localizations.romanian;
      case 'sr':
        return localizations.serbian;
      case 'sk':
        return localizations.slovak;
      case 'sl':
        return localizations.slovenian;
      case 'sv':
        return localizations.swedish;
      case 'th':
        return localizations.thai;
      case 'tr':
        return localizations.turkish;
      case 'uk':
        return localizations.ukrainian;
      case 'vi':
        return localizations.vietnamese;
      default:
        return code;
    }
  }

  @override
  @override
  Widget build(BuildContext context) {
    final appState = Provider.of<AppState>(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.settings),
        centerTitle: true,
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsTreeSidebar(
            groups: _tree,
            selectedId: _selectedSection,
            onSelected: _jumpTo,
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: ListView(
              key: const Key('settingsContentScroll'),
              controller: _scrollController,
              padding: ScreenSize.adaptivePadding(context),
              children: [
                // ---- Storage backend (SQLite vs local files)
                // ---- Backup & Sync card
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Backup & Sync',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'All dictionaries, settings and clipboard/history data '
                          'in one archive',
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              icon: const Icon(Icons.backup, size: 18),
                              label: const Text('Backup everything'),
                              onPressed: () async {
                                final backup = FullBackupService();
                                try {
                                  final zip = await backup.buildBackup();
                                  final picked =
                                      await FilePickerService.saveFile(
                                        context,
                                        title: 'Save a full backup',
                                        fileName:
                                            FullBackupService.backupFileName(),
                                        extensions: const ['zip'],
                                        rememberKey: 'backup',
                                      );
                                  if (picked == null) return;
                                  await File(
                                    picked,
                                  ).writeAsBytes(zip, flush: true);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'backup saved (${zip.length ~/ 1024} KB)',
                                      ),
                                    ),
                                  );
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('backup failed: $e'),
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.restore, size: 18),
                              label: const Text('Restore backup'),
                              onPressed: () async {
                                final backup = FullBackupService();
                                final path = await FilePickerService.pickFile(
                                  context,
                                  title: 'Restore a full backup',
                                  extensions: const ['zip'],
                                  rememberKey: 'backup',
                                );
                                if (path == null) return;
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('restoring...'),
                                    duration: Duration(seconds: 1),
                                  ),
                                );
                                try {
                                  final zip = await File(path).readAsBytes();
                                  final counts = await backup.restore(zip);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'restored ${counts.settings} settings, '
                                        '${counts.docs} documents, '
                                        '${counts.dictionaries} dictionaries',
                                      ),
                                    ),
                                  );
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('restore failed: $e'),
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        _cloudSyncSection(context),
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: Text(
                            'Cloud sync uses a Supabase lang_sync table '
                            '(user_id, key, payload). Upload replaces the remote '
                            'copy; download replaces local.',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.storage_rounded),
                        title: const Text('Storage backend'),
                        subtitle: Text(
                          appState.storageBackend == 'files'
                              ? 'Local files (JSON per store, human-readable)'
                              : 'SQLite database (single file, faster queries)',
                        ),
                      ),
                      RadioListTile<String>(
                        dense: true,
                        title: const Text('SQLite'),
                        subtitle: const Text(
                          'lang_storage.db — one table per document key',
                        ),
                        value: 'sqlite',
                        groupValue: appState.storageBackend,
                        onChanged: (v) {
                          if (v != null) appState.setStorageBackend(v);
                        },
                      ),
                      RadioListTile<String>(
                        dense: true,
                        title: const Text('Local files'),
                        subtitle: const Text(
                          'lang_storage/ — one JSON file per store',
                        ),
                        value: 'files',
                        groupValue: appState.storageBackend,
                        onChanged: (v) {
                          if (v != null) appState.setStorageBackend(v);
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: Text(
                          'Applies to the clipboard and screenshot managers '
                          '(including image payloads: SQLite BLOBs vs files on '
                          'disk), history and saved words. Existing data imports '
                          'automatically on next start; dictionary databases are '
                          'always SQLite.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.6),
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Profile card at top
                Card(
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.person)),
                    title: Text(() {
                      final p = context.watch<UserProfileProvider>().profile;
                      return p.displayName.isEmpty
                          ? 'Set up profile'
                          : p.displayName;
                    }()),
                    subtitle: Text(() {
                      final p = context.watch<UserProfileProvider>().profile;
                      return '${p.languageTag} • Lv ${p.level} • ${p.xp} XP';
                    }()),
                    trailing: const Icon(Icons.edit),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const UserProfileEditor(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                // General settings section
                Text(
                  AppLocalizations.of(context)!.generalSettings,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),

                // Language selection
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.dictionaryLanguage,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                          ),
                          initialValue: () {
                            // Double-check that the value is valid at build time
                            final currentLang = appState.language;
                            if (LanguageOption.all.any(
                              (option) => option.code == currentLang,
                            )) {
                              return currentLang;
                            } else {
                              // If the value is invalid right now, return default
                              return 'ja';
                            }
                          }(),
                          items: [
                            for (final languageOption in LanguageOption.all)
                              DropdownMenuItem(
                                value: languageOption.code,
                                child: Text(
                                  _getLanguageName(
                                    context,
                                    languageOption.code,
                                  ),
                                ),
                              ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              appState.setLanguage(value);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),

                // Theme settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.appearance,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        // Theme mode selection
                        ListTile(
                          title: Text(AppLocalizations.of(context)!.themeMode),
                          subtitle: Text(
                            AppLocalizations.of(context)!.themeModeSubtitle,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: DropdownButtonFormField<ThemeMode>(
                            initialValue: appState.themeMode,
                            decoration: const InputDecoration(
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: ThemeMode.system,
                                child: Text(
                                  AppLocalizations.of(context)!.systemTheme,
                                ),
                              ),
                              DropdownMenuItem(
                                value: ThemeMode.light,
                                child: Text(
                                  AppLocalizations.of(context)!.lightTheme,
                                ),
                              ),
                              DropdownMenuItem(
                                value: ThemeMode.dark,
                                child: Text(
                                  AppLocalizations.of(context)!.darkTheme,
                                ),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                appState.setThemeMode(value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Search settings section
                Text(
                  AppLocalizations.of(context)!.uiAndNavigation,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),

                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.autoHideNavigation,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.hideNavigationBottom,
                          ),
                          value: appState.autoHideNavigation,
                          onChanged: (value) =>
                              appState.setAutoHideNavigation(value),
                        ),
                        const Divider(),
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.defaultFlexMode,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.useFlexibleGrid,
                          ),
                          value: appState.defaultFlexMode,
                          onChanged: (value) =>
                              appState.setDefaultFlexMode(value),
                        ),
                        const Divider(),
                        ListTile(
                          title: Text(
                            AppLocalizations.of(context)!.keyboardShortcuts,
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(AppLocalizations.of(context)!.ctrl1Search),
                              Text(AppLocalizations.of(context)!.ctrl2Reader),
                              Text(AppLocalizations.of(context)!.ctrl3Lists),
                              Text(
                                AppLocalizations.of(context)!.ctrl4Dictionaries,
                              ),
                              Text(
                                AppLocalizations.of(context)!.ctrl5Translator,
                              ),
                              Text(AppLocalizations.of(context)!.ctrl6Settings),
                            ],
                          ),
                        ),
                        const Divider(),
                        // Script input conversion setting
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.scriptConversionTitle,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(
                              context,
                            )!.convertRomanizedToScript,
                          ),
                          value: appState.autoConvertInput,
                          onChanged: (value) {
                            appState.setAutoConvertInput(value);
                          },
                        ),
                        const Divider(),
                        // Default screen selection
                        ListTile(
                          title: Text(
                            AppLocalizations.of(context)!.defaultScreen,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.defaultScreenSubtitle,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: DropdownButtonFormField<int>(
                            initialValue:
                                (appState.defaultScreenIndex >= 0 &&
                                    appState.defaultScreenIndex <
                                        navDestinations.length)
                                ? appState.defaultScreenIndex
                                : 0, // fallback to 0 if current value is invalid
                            decoration: const InputDecoration(
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                            ),
                            items: [
                              for (var i = 0; i < navDestinations.length; i++)
                                DropdownMenuItem(
                                  value: i,
                                  child: Text(
                                    navDestinations[i].resolveLabel(
                                      AppLocalizations.of(context)!,
                                    ),
                                  ),
                                ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                appState.setDefaultScreenIndex(value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(height: 16),
                        // Zoom level control
                        ListTile(
                          title: Text(AppLocalizations.of(context)!.zoomLevel),
                          subtitle: Text(
                            AppLocalizations.of(context)!.zoomLevelSubtitle,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Slider(
                                  value: appState.zoomLevel,
                                  min: 0.5,
                                  max: 3.0,
                                  divisions:
                                      50, // Provides 0.05 increments between 0.5 and 3.0
                                  label:
                                      '${appState.zoomLevel.toStringAsFixed(2)}x',
                                  onChanged: (value) {
                                    appState.setZoomLevel(value);
                                  },
                                ),
                              ),
                              Text(
                                '${appState.zoomLevel.toStringAsFixed(2)}x',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        // Font size control
                        ListTile(
                          title: Text(AppLocalizations.of(context)!.fontSize),
                          subtitle: Text(
                            AppLocalizations.of(context)!.fontSizeSubtitle,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Slider(
                                  value: appState.fontSizeMultiplier,
                                  min: 0.8,
                                  max: FontZoom.maxMultiplier,
                                  divisions:
                                      34, // 0.05 increments between 0.8 and 2.5
                                  label:
                                      '${(appState.fontSizeMultiplier * 100).round()}%',
                                  onChanged: (value) {
                                    appState.setFontSizeMultiplier(value);
                                  },
                                ),
                              ),
                              Text(
                                '${(appState.fontSizeMultiplier * 100).round()}%',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Wrap(
                            spacing: 8,
                            children: [
                              for (final preset in FontZoom.presets)
                                ChoiceChip(
                                  label: Text('${preset}x'),
                                  selected:
                                      (appState.fontSizeMultiplier - preset)
                                          .abs() <
                                      0.01,
                                  onSelected: (_) =>
                                      appState.setFontZoomPreset(preset),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Row(
                            children: [
                              const SizedBox(
                                width: 110,
                                child: Text('Ctrl+scroll step'),
                              ),
                              Expanded(
                                child: Slider(
                                  value: appState.fontZoomStep,
                                  min: FontZoom.minStep,
                                  max: FontZoom.maxStep,
                                  divisions: 24, // 0.02 increments
                                  label:
                                      '+${appState.fontZoomStep.toStringAsFixed(2)}x',
                                  onChanged: appState.setFontZoomStep,
                                ),
                              ),
                              SizedBox(
                                width: 52,
                                child: Text(
                                  '+${appState.fontZoomStep.toStringAsFixed(2)}x',
                                  textAlign: TextAlign.end,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Divider(),
                        // Per-section font size multipliers
                        Text(
                          AppLocalizations.of(context)!.fontGroupSizes,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(context)!.fontGroupHeaders,
                          group: 'headers',
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(
                            context,
                          )!.fontGroupSentences,
                          group: 'sentences',
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(
                            context,
                          )!.fontGroupTranslations,
                          group: 'translations',
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(context)!.fontGroupWords,
                          group: 'words',
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(context)!.fontGroupKanji,
                          group: 'kanji',
                        ),
                        _FontGroupSlider(
                          label: AppLocalizations.of(context)!.fontGroupUi,
                          group: 'ui',
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Search settings section
                Text(
                  AppLocalizations.of(context)!.searchSettings,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),

                // Search options
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.searchOptions,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        const ClipboardSettings(),
                      ],
                    ),
                  ),
                ),

                // Display options
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.displayOptions,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.showParticles,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.highlightParticles,
                          ),
                          value: appState.showParticles,
                          onChanged: (value) {
                            appState.setShowParticles(value);
                          },
                        ),
                        const Divider(),
                        SwitchListTile(
                          title: Text(AppLocalizations.of(context)!.showKanji),
                          subtitle: Text(
                            AppLocalizations.of(context)!.displayKanjiInfo,
                          ),
                          value: appState.showKanji,
                          onChanged: (value) {
                            appState.setShowKanji(value);
                          },
                        ),
                        const Divider(),
                        ListTile(
                          title: Text(
                            AppLocalizations.of(context)!.minFrequency,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.filterByFrequency,
                          ),
                          trailing: SizedBox(
                            width: 100,
                            child: TextField(
                              contextMenuBuilder: AppContextMenu.editable,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                              ),
                              controller: TextEditingController(
                                text: appState.minFrequency.toString(),
                              ),
                              onChanged: (value) {
                                final intValue = int.tryParse(value);
                                if (intValue != null) {
                                  appState.setMinFrequency(intValue);
                                }
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Popup dictionary settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.popupDictionary,
                          style: TextStyle(
                            fontSize: fs(context, 15, 'headers'),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          AppLocalizations.of(context)!.popupDictionarySubtitle,
                          style: TextStyle(
                            fontSize: fs(context, 11, 'ui'),
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const PopupDictionarySettings(),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Live OCR settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.liveOcrSection,
                          style: TextStyle(
                            fontSize: fs(context, 15, 'headers'),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          AppLocalizations.of(context)!.liveOcrSectionSubtitle,
                          style: TextStyle(
                            fontSize: fs(context, 11, 'ui'),
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const LiveOcrSettings(),
                        const Divider(),
                        const ScreenshotPathSettings(),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Global hotkeys section
                Text(
                  AppLocalizations.of(context)!.globalHotkeys,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.globalHotkeysSubtitle,
                          style: TextStyle(
                            fontSize: fs(context, 11, 'ui'),
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final entry in _globalHotkeys)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(
                              children: [
                                Flexible(
                                  flex: 3,
                                  child: Text(
                                    entry.$1,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: fs(context, 12, 'ui'),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    entry.$2,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.end,
                                    style: TextStyle(
                                      fontSize: fs(context, 12, 'ui'),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Advanced settings section
                Text(
                  AppLocalizations.of(context)!.advancedSettings,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),

                // Anki Decks and Profiles settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.ankiProfiles,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        // Anki Deck Selection
                        ScreenSize.isCompact(context)
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    AppLocalizations.of(
                                      context,
                                    )!.currentAnkiDeck,
                                  ),
                                  const SizedBox(height: 8),
                                  DropdownButtonFormField<String>(
                                    decoration: const InputDecoration(
                                      border: OutlineInputBorder(),
                                      contentPadding: EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                    ),
                                    initialValue:
                                        appState.ankiDecks.contains(
                                          appState.currentAnkiDeck,
                                        )
                                        ? appState.currentAnkiDeck
                                        : (appState.ankiDecks.isNotEmpty
                                              ? appState.ankiDecks.first
                                              : 'Default'),
                                    items: appState.ankiDecks.isNotEmpty
                                        ? appState.ankiDecks.map((deck) {
                                            return DropdownMenuItem(
                                              value: deck,
                                              child: Text(deck),
                                            );
                                          }).toList()
                                        : [
                                            const DropdownMenuItem(
                                              value: 'Default',
                                              child: Text('Default'),
                                            ),
                                          ],
                                    onChanged: (value) {
                                      if (value != null) {
                                        appState.setCurrentAnkiDeck(value);
                                      }
                                    },
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Text(
                                      AppLocalizations.of(
                                        context,
                                      )!.currentAnkiDeck,
                                    ),
                                  ),
                                  Expanded(
                                    flex: 4,
                                    child: DropdownButtonFormField<String>(
                                      decoration: const InputDecoration(
                                        border: OutlineInputBorder(),
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                      ),
                                      initialValue:
                                          appState.ankiDecks.contains(
                                            appState.currentAnkiDeck,
                                          )
                                          ? appState.currentAnkiDeck
                                          : (appState.ankiDecks.isNotEmpty
                                                ? appState.ankiDecks.first
                                                : 'Default'),
                                      items: appState.ankiDecks.isNotEmpty
                                          ? appState.ankiDecks.map((deck) {
                                              return DropdownMenuItem(
                                                value: deck,
                                                child: Text(deck),
                                              );
                                            }).toList()
                                          : [
                                              const DropdownMenuItem(
                                                value: 'Default',
                                                child: Text('Default'),
                                              ),
                                            ],
                                      onChanged: (value) {
                                        if (value != null) {
                                          appState.setCurrentAnkiDeck(value);
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                        const SizedBox(height: 16),
                        // Profile Selection
                        ScreenSize.isCompact(context)
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    AppLocalizations.of(
                                      context,
                                    )!.currentProfile,
                                  ),
                                  const SizedBox(height: 8),
                                  DropdownButtonFormField<String>(
                                    decoration: const InputDecoration(
                                      border: OutlineInputBorder(),
                                      contentPadding: EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                    ),
                                    initialValue:
                                        appState.profiles.contains(
                                          appState.currentProfile,
                                        )
                                        ? appState.currentProfile
                                        : (appState.profiles.isNotEmpty
                                              ? appState.profiles.first
                                              : 'Default'),
                                    items: appState.profiles.isNotEmpty
                                        ? appState.profiles.map((profile) {
                                            return DropdownMenuItem(
                                              value: profile,
                                              child: Text(profile),
                                            );
                                          }).toList()
                                        : [
                                            const DropdownMenuItem(
                                              value: 'Default',
                                              child: Text('Default'),
                                            ),
                                          ],
                                    onChanged: (value) {
                                      if (value != null) {
                                        appState.setCurrentProfile(value);
                                      }
                                    },
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Text(
                                      AppLocalizations.of(
                                        context,
                                      )!.currentProfile,
                                    ),
                                  ),
                                  Expanded(
                                    flex: 4,
                                    child: DropdownButtonFormField<String>(
                                      decoration: const InputDecoration(
                                        border: OutlineInputBorder(),
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                      ),
                                      initialValue:
                                          appState.profiles.contains(
                                            appState.currentProfile,
                                          )
                                          ? appState.currentProfile
                                          : (appState.profiles.isNotEmpty
                                                ? appState.profiles.first
                                                : 'Default'),
                                      items: appState.profiles.isNotEmpty
                                          ? appState.profiles.map((profile) {
                                              return DropdownMenuItem(
                                                value: profile,
                                                child: Text(profile),
                                              );
                                            }).toList()
                                          : [
                                              const DropdownMenuItem(
                                                value: 'Default',
                                                child: Text('Default'),
                                              ),
                                            ],
                                      onChanged: (value) {
                                        if (value != null) {
                                          appState.setCurrentProfile(value);
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                      ],
                    ),
                  ),
                ),

                // AnkiConnect settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'AnkiConnect',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Switch(
                              value: appState.ankiConnectEnabled,
                              onChanged: (v) =>
                                  appState.setAnkiConnectEnabled(v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (appState.ankiConnectEnabled) ...[
                          // Connection URL
                          Text(
                            'API URL',
                            style: TextStyle(fontSize: fs(context, 13)),
                          ),
                          const SizedBox(height: 4),
                          TextField(
                            contextMenuBuilder: AppContextMenu.editable,
                            decoration: const InputDecoration(
                              border: OutlineInputBorder(),
                              hintText: 'http://127.0.0.1:8765',
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              isDense: true,
                            ),
                            controller: TextEditingController(
                              text: appState.ankiConnectUrl,
                            ),
                            onChanged: (v) => appState.setAnkiConnectUrl(v),
                          ),
                          const SizedBox(height: 12),
                          // Test connection button + status
                          ElevatedButton.icon(
                            onPressed: () async {
                              final service = AnkiConnectService(
                                appState.ankiConnectUrl,
                              );
                              final ok = await service.testConnection();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      ok
                                          ? 'AnkiConnect connected'
                                          : 'Connection failed',
                                    ),
                                    backgroundColor: ok
                                        ? Colors.green
                                        : Colors.red,
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.wifi_find, size: 18),
                            label: const Text('Test Connection'),
                          ),
                          const SizedBox(height: 12),
                          // Deck selection
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    isDense: true,
                                    labelText: 'Deck',
                                  ),
                                  initialValue:
                                      appState.ankiDecks.contains(
                                        appState.currentAnkiDeck,
                                      )
                                      ? appState.currentAnkiDeck
                                      : (appState.ankiDecks.isNotEmpty
                                            ? appState.ankiDecks.first
                                            : 'Default'),
                                  items: appState.ankiDecks
                                      .map(
                                        (d) => DropdownMenuItem(
                                          value: d,
                                          child: Text(d),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null)
                                      appState.setCurrentAnkiDeck(v);
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(Icons.refresh, size: 20),
                                tooltip: 'Fetch decks from AnkiConnect',
                                onPressed: () async {
                                  final service = AnkiConnectService(
                                    appState.ankiConnectUrl,
                                  );
                                  try {
                                    // AnkiConnect answers a null result to an
                                    // origin it has not approved, so the gate
                                    // has to be attempted before the first
                                    // enumeration
                                    await service.requestPermission();
                                    final decks = await service.getDeckNames();
                                    appState.setAnkiDecks(decks);
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Found ${decks.length} decks',
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(content: Text('Failed: $e')),
                                      );
                                    }
                                  }
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          // Note model selection
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  contextMenuBuilder: AppContextMenu.editable,
                                  decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    hintText: 'Basic',
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    isDense: true,
                                    labelText: 'Note Type',
                                  ),
                                  controller: TextEditingController(
                                    text: appState.ankiConnectModel,
                                  ),
                                  onChanged: (v) =>
                                      appState.setAnkiConnectModel(v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(Icons.refresh, size: 20),
                                tooltip: 'Fetch note types from AnkiConnect',
                                onPressed: () async {
                                  final service = AnkiConnectService(
                                    appState.ankiConnectUrl,
                                  );
                                  try {
                                    await service.requestPermission();
                                    final models = await service
                                        .getModelNames();
                                    if (context.mounted) {
                                      showDialog(
                                        context: context,
                                        builder: (ctx) => SimpleDialog(
                                          title: const Text('Select Note Type'),
                                          children: models
                                              .map(
                                                (m) => SimpleDialogOption(
                                                  onPressed: () {
                                                    appState
                                                        .setAnkiConnectModel(m);
                                                    Navigator.pop(ctx);
                                                  },
                                                  child: Text(m),
                                                ),
                                              )
                                              .toList(),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(content: Text('Failed: $e')),
                                      );
                                    }
                                  }
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          // Sync on save toggle
                          SwitchListTile(
                            title: Text(
                              'Auto-sync to Anki',
                              style: TextStyle(fontSize: fs(context, 14)),
                            ),
                            subtitle: Text(
                              'Send to Anki when saving a word',
                              style: TextStyle(fontSize: fs(context, 12)),
                            ),
                            value: appState.ankiSyncOnSave,
                            onChanged: (v) => appState.setAnkiSyncOnSave(v),
                            dense: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                // WhisperSubs transcription server (video tab)
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'WhisperSubs',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'On-demand subtitles for the video tab: the server '
                          'transcribes the loaded YouTube video and the SRT '
                          'becomes a subtitle track.',
                          style: TextStyle(
                            fontSize: fs(context, 12),
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Server URL',
                          style: TextStyle(fontSize: fs(context, 13)),
                        ),
                        const SizedBox(height: 4),
                        TextField(
                          contextMenuBuilder: AppContextMenu.editable,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            hintText: 'http://192.168.1.10:8000',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            isDense: true,
                          ),
                          controller: TextEditingController(
                            text: appState.whisperSubsUrl,
                          ),
                          onChanged: (v) => appState.setWhisperSubsUrl(v),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'API key',
                          style: TextStyle(fontSize: fs(context, 13)),
                        ),
                        const SizedBox(height: 4),
                        TextField(
                          contextMenuBuilder: AppContextMenu.editable,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            hintText:
                                'created on the server: POST /auth/api-keys',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            isDense: true,
                          ),
                          obscureText: true,
                          controller: TextEditingController(
                            text: appState.whisperSubsApiKey,
                          ),
                          onChanged: (v) => appState.setWhisperSubsApiKey(v),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: () async {
                            final service = WhisperSubsService(
                              baseUrl: appState.whisperSubsUrl,
                              apiKey: appState.whisperSubsApiKey,
                            );
                            try {
                              final me = await service.authMe();
                              final name = me['username'] ?? '?';
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Connected as $name'),
                                    backgroundColor: Colors.green,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('$e'),
                                    backgroundColor: Colors.red,
                                  ),
                                );
                              }
                            }
                          },
                          icon: const Icon(Icons.wifi_find, size: 18),
                          label: const Text('Test Connection'),
                        ),
                      ],
                    ),
                  ),
                ),

                // Clipboard and Forvo settings
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.enhancedFeatures,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.clipboardAutoDetect,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.autoDetectProcessText,
                          ),
                          value: appState.clipboardAutoDetect,
                          onChanged: (value) {
                            appState.setClipboardAutoDetect(value);
                          },
                        ),
                        const Divider(),
                        SwitchListTile(
                          title: Text(AppLocalizations.of(context)!.forvoAudio),
                          subtitle: Text(
                            AppLocalizations.of(
                              context,
                            )!.enableForvoPronunciations,
                          ),
                          value: appState.forvoAudioEnabled,
                          onChanged: (value) {
                            appState.setForvoAudioEnabled(value);
                          },
                        ),
                        if (appState.forvoAudioEnabled) ...[
                          const SizedBox(height: 8),
                          ScreenSize.isCompact(context)
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Forvo API Key'),
                                    const SizedBox(height: 8),
                                    TextField(
                                      contextMenuBuilder:
                                          AppContextMenu.editable,
                                      decoration: const InputDecoration(
                                        border: OutlineInputBorder(),
                                        hintText: 'Enter your Forvo API key',
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                      ),
                                      obscureText: true,
                                      controller: TextEditingController(
                                        text: appState.forvoApiKey,
                                      ),
                                      onChanged: (value) {
                                        appState.setForvoApiKey(value);
                                      },
                                    ),
                                  ],
                                )
                              : Row(
                                  children: [
                                    const Expanded(
                                      flex: 3,
                                      child: Text('Forvo API Key'),
                                    ),
                                    Expanded(
                                      flex: 4,
                                      child: TextField(
                                        contextMenuBuilder:
                                            AppContextMenu.editable,
                                        decoration: const InputDecoration(
                                          border: OutlineInputBorder(),
                                          hintText: 'Enter your Forvo API key',
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                        ),
                                        obscureText: true,
                                        controller: TextEditingController(
                                          text: appState.forvoApiKey,
                                        ),
                                        onChanged: (value) {
                                          appState.setForvoApiKey(value);
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                        ],
                        const Divider(),
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.autoTranslation,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(context)!.autoTranslateWords,
                          ),
                          value: appState.autoTranslate,
                          onChanged: (value) {
                            appState.setAutoTranslate(value);
                          },
                        ),
                        const Divider(),
                        SwitchListTile(
                          title: Text(
                            AppLocalizations.of(context)!.autoPasteReader,
                          ),
                          subtitle: Text(
                            AppLocalizations.of(
                              context,
                            )!.autoPasteReaderSubtitle,
                          ),
                          value: appState.autoPasteReader,
                          onChanged: (value) {
                            appState.setAutoPasteReader(value);
                          },
                        ),
                        SwitchListTile(
                          title: const Text('Inline Definitions'),
                          subtitle: const Text(
                            'Show definition text below each word',
                          ),
                          value: appState.showInlineDefinitions,
                          onChanged: (value) {
                            appState.setShowInlineDefinitions(value);
                          },
                        ),
                        SwitchListTile(
                          title: const Text('Hover Definitions'),
                          subtitle: const Text(
                            'Show definition popup on hover / long-press',
                          ),
                          value: appState.showHoverDefinitions,
                          onChanged: (value) {
                            appState.setShowHoverDefinitions(value);
                          },
                        ),
                        const Divider(),
                        ListTile(
                          title: const Text('Translation Provider'),
                          subtitle: const Text(
                            'Choose engine for sentence/word translation',
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: DropdownButtonFormField<TranslationProvider>(
                            initialValue: appState.translationProvider,
                            decoration: const InputDecoration(
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: TranslationProvider.googleCloud,
                                child: Text('Google Cloud (free, online)'),
                              ),
                              DropdownMenuItem(
                                value: TranslationProvider.mlKit,
                                child: Text('ML Kit (offline, on-device)'),
                              ),
                              DropdownMenuItem(
                                value: TranslationProvider.gemini,
                                child: Text('Gemini AI (requires API key)'),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                appState.setTranslationProvider(value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Dictionaries section
                Text(
                  AppLocalizations.of(context)!.dictionaries,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    children: [
                      // The Yomitan settings live in this screen now: they used
                      // to open a second, separate settings screen, which split
                      // one configuration task across two UIs.
                      ExpansionTile(
                        key: const Key('yomitanSettingsSection'),
                        leading: const Icon(Icons.tune),
                        title: const Text('Popup and Yomitan settings'),
                        subtitle: const Text(
                          'Profiles, scanning, popup, audio, anki export settings',
                        ),
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 8,
                            ),
                            child: const YomitanSettingsScreen(inline: true),
                          ),
                        ],
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.library_books),
                        title: const Text('Manage Dictionaries'),
                        subtitle: const Text(
                          'Enable/disable, reorder, set priority per dictionary',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) =>
                                  const DictionaryListScreen(),
                            ),
                          );
                        },
                      ),
                      const Divider(height: 1),
                      const Divider(height: 1),
                      // Settings-only dictionary import/export: one place.
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Import and export dictionaries',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Import or export a Yomichan .zip bundle, or a '
                              'Yomitan collection. The dictionary screen still '
                              'holds the per-dictionary controls.',
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.file_upload, size: 18),
                                  label: const Text('Import bundle'),
                                  onPressed: () async {
                                    final bundle = DictionaryBundleService();
                                    final path =
                                        await FilePickerService.pickFile(
                                          context,
                                          title: 'Import a dictionary bundle',
                                          extensions: const ['zip'],
                                          rememberKey: 'import',
                                        );
                                    if (path == null) return;
                                    try {
                                      final n = await bundle.importAll(
                                        await File(path).readAsBytes(),
                                      );
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'imported $n dictionaries',
                                          ),
                                        ),
                                      );
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text('import failed: $e'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                ),
                                OutlinedButton.icon(
                                  icon: const Icon(
                                    Icons.file_download,
                                    size: 18,
                                  ),
                                  label: const Text('Export bundle'),
                                  onPressed: () async {
                                    final bundle = DictionaryBundleService();
                                    final picked =
                                        await FilePickerService.saveFile(
                                          context,
                                          title: 'Export all dictionaries',
                                          fileName: 'lang_dictionaries.zip',
                                          extensions: const ['zip'],
                                          rememberKey: 'export',
                                        );
                                    if (picked == null) return;
                                    try {
                                      final bytes = await bundle.exportAll();
                                      await File(
                                        picked,
                                      ).writeAsBytes(bytes, flush: true);
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'exported (${bytes.length ~/ 1024} KB)',
                                          ),
                                        ),
                                      );
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text('export failed: \$e'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                ),
                                OutlinedButton.icon(
                                  icon: const Icon(
                                    Icons.collections_bookmark,
                                    size: 18,
                                  ),
                                  label: const Text('Import collection'),
                                  onPressed: () =>
                                      _importCollectionSettings(context),
                                ),
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.save_alt, size: 18),
                                  label: const Text('Export collection'),
                                  onPressed: () =>
                                      _exportCollectionSettings(context),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // About section
                Text(
                  AppLocalizations.of(context)!.about,
                  style: TextStyle(
                    fontSize: fs(context, 18, 'headers'),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),

                Card(
                  elevation: 1,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.appName,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: fs(context, 16, 'headers'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(AppLocalizations.of(context)!.version('1.0.0')),
                        const SizedBox(height: 16),
                        Text(
                          AppLocalizations.of(
                            context,
                          )!.multilingualLearningTool,
                          style: TextStyle(fontSize: fs(context, 14)),
                        ),
                        const SizedBox(height: 16),
                        TextButton(
                          onPressed: () {
                            // Open privacy policy
                          },
                          child: Text(
                            AppLocalizations.of(context)!.privacyPolicy,
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            // Open terms of service
                          },
                          child: Text(
                            AppLocalizations.of(context)!.termsOfService,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),
                const _LayoutSection(),

                const SizedBox(height: 16),
                const _CloudSyncSection(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Layout mode, padding/margin/border scales and content geometry.
class _LayoutSection extends StatelessWidget {
  const _LayoutSection();

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    Widget row(
      String label,
      double value,
      ValueChanged<double> onChange, {
      double min = 0.3,
      double max = 2.5,
    }) {
      return Row(
        children: [
          SizedBox(width: 130, child: Text(label)),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: 22,
              label: value.toStringAsFixed(2),
              onChanged: onChange,
            ),
          ),
          SizedBox(
            width: 46,
            child: Text(
              value.toStringAsFixed(2),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Layout',
          style: TextStyle(
            fontSize: fs(context, 18, 'headers'),
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        Card(
          elevation: 1,
          margin: const EdgeInsets.symmetric(vertical: 8),
          child: Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Mode picker
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'auto', label: Text('Auto')),
                    ButtonSegment(value: 'mobile', label: Text('Mobile')),
                    ButtonSegment(value: 'tablet', label: Text('Tablet')),
                    ButtonSegment(value: 'desktop', label: Text('Desktop')),
                  ],
                  selected: {appState.layoutMode},
                  onSelectionChanged: (s) => appState.setLayoutMode(s.first),
                ),
                const SizedBox(height: 12),
                row('Padding', appState.paddingScale, appState.setPaddingScale),
                row('Margins', appState.marginScale, appState.setMarginScale),
                row(
                  'Border radius',
                  appState.borderRadiusScale,
                  appState.setBorderRadiusScale,
                ),
                row(
                  'Border width',
                  appState.borderWidthScale,
                  appState.setBorderWidthScale,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Cloud sync section: shows Supabase connection status and last manual
/// sync of saved words / history; only appears when Supabase is configured.
class _CloudSyncSection extends StatelessWidget {
  const _CloudSyncSection();

  @override
  Widget build(BuildContext context) {
    final supabase = context.watch<SupabaseProvider?>();
    final sync = context.watch<UserDataProvider?>();
    if (supabase == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Cloud Sync',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Card(
          elevation: 1,
          margin: const EdgeInsets.symmetric(vertical: 8),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      supabase.isAuthenticated
                          ? Icons.cloud_done
                          : Icons.cloud_off,
                      color: supabase.isAuthenticated
                          ? Colors.green
                          : Colors.grey,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      supabase.isAuthenticated
                          ? 'Connected ($formatShortUserId(supabase.userId))'
                          : 'Not connected',
                    ),
                  ],
                ),
                if (sync != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    sync.lastSync == null
                        ? 'Never synced'
                        : 'Last sync: ${sync.lastSync!.toLocal()}',
                    style: TextStyle(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.6),
                      fontSize: 12,
                    ),
                  ),
                  if (sync.error != null)
                    Text(
                      'Error: ${sync.error}',
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: sync.syncing
                        ? null
                        : () async {
                            final appState = context.read<AppState>();
                            final localWords = <Map<String, dynamic>>[
                              for (final w in appState.savedWords)
                                {'word': w, ...?appState.savedWordsDetails[w]},
                            ];
                            await sync.syncSavedWords(localWords);
                            // Apply pull: words only remote become local
                            final missing = sync.lastPulledWords;
                            for (final r in missing) {
                              final w = r['word'] as String?;
                              if (w != null) {
                                appState.addSavedWord(w, details: r);
                              }
                            }
                            // History: append-only sync via seen_words table
                            final history = HistoryService.instance;
                            await sync.syncHistory(history.items);
                          },
                    icon: sync.syncing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync),
                    label: Text(sync.syncing ? 'Syncing…' : 'Sync now'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One slider row for a per-section font multiplier.
class _FontGroupSlider extends StatelessWidget {
  final String label;
  final String group;

  const _FontGroupSlider({required this.label, required this.group});

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final value = switch (group) {
      'headers' => appState.fontSettings.headers,
      'sentences' => appState.fontSettings.sentences,
      'translations' => appState.fontSettings.translations,
      'words' => appState.fontSettings.words,
      'kanji' => appState.fontSettings.kanji,
      _ => appState.fontSettings.ui,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Row(
        children: [
          SizedBox(width: 110, child: Text(label)),
          Expanded(
            child: Slider(
              value: value,
              min: 0.5,
              max: 3.0,
              divisions: 25, // 0.1 increments
              label: 'x$value',
              onChanged: (v) => appState.setFontGroup(group, v),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              'x${value.toStringAsFixed(1)}',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ],
      ),
    );
  }
}

Widget _cloudSyncSection(BuildContext context) {
  final cloud = CloudSyncService();
  // the availability probe touches the Supabase client, which only
  // exists when the app was built with credentials; a failure here must
  // not take the whole settings screen down with it
  bool available;
  try {
    available = cloud.isAvailable;
  } catch (_) {
    available = false;
  }
  if (!available) {
    return const Text(
      'Cloud sync: sign in to Supabase to sync across devices',
      style: TextStyle(fontSize: 12),
    );
  }
  return Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      OutlinedButton.icon(
        icon: const Icon(Icons.cloud_upload, size: 18),
        label: const Text('Upload to cloud'),
        onPressed: () async {
          try {
            final size = await cloud.pushAll();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('uploaded (${size ~/ 1024} KB)')),
            );
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('upload failed: $e')));
            }
          }
        },
      ),
      OutlinedButton.icon(
        icon: const Icon(Icons.cloud_download, size: 18),
        label: const Text('Download from cloud'),
        onPressed: () async {
          try {
            final counts = await cloud.pullAll();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'restored ${counts.settings} settings, '
                  '${counts.docs} documents, '
                  '${counts.dictionaries} dictionaries',
                ),
              ),
            );
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('download failed: $e')));
            }
          }
        },
      ),
    ],
  );
}

/// Import a Yomitan dictionary collection (the dexie-format json
/// Yomitan exports) and show what it contains.
Future<void> _importCollectionSettings(BuildContext context) async {
  final path = await FilePickerService.pickFile(
    // ignore: use_build_context_synchronously
    context,
    title: 'Import a Yomitan dictionary collection',
    extensions: const ['json'],
    rememberKey: 'import',
  );
  if (path == null) return;
  final collection = YomitanDictionaryCollectionService.parse(
    File(path).readAsStringSync(),
  );
  // ignore: use_build_context_synchronously
  final ctx = context;
  if (!ctx.mounted) return;
  if (collection == null) {
    ScaffoldMessenger.of(ctx).showSnackBar(
      const SnackBar(content: Text('not a Yomitan dictionary collection')),
    );
    return;
  }
  await showDialog<void>(
    // ignore: use_build_context_synchronously
    context: ctx,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Yomitan collection'),
      content: SingleChildScrollView(
        child: Text(
          [
            '${collection.dictionaries.length} dictionaries, '
                '${collection.totalTerms} terms',
            ...collection.dictionaries
                .take(20)
                .map((d) => '• ${d.title} (${d.termCount ?? 0} terms)'),
          ].join('\n'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// Export the installed dictionary list as a Yomitan collection.
Future<void> _exportCollectionSettings(BuildContext context) async {
  final picked = await FilePickerService.saveFile(
    // ignore: use_build_context_synchronously
    context,
    title: 'Export the dictionary collection',
    fileName: 'yomitan-dictionaries.json',
    extensions: const ['json'],
    rememberKey: 'export',
  );
  if (picked == null) return;
  try {
    final installed = await YomichanService().getDictionaries();
    await File(picked).writeAsString(
      YomitanDictionaryCollectionService.export(
        DictionaryCollection([
          for (final d in installed)
            CollectionDictionary(title: d.title, revision: d.revision),
        ]),
      ),
    );
    // ignore: use_build_context_synchronously
    final ctx = context;
    if (!ctx.mounted) return;
    ScaffoldMessenger.of(ctx).showSnackBar(
      SnackBar(content: Text('exported ${installed.length} dictionaries')),
    );
  } catch (e) {
    // ignore: use_build_context_synchronously
    final ctx = context;
    if (!ctx.mounted) return;
    ScaffoldMessenger.of(
      ctx,
    ).showSnackBar(SnackBar(content: Text('export failed: $e')));
  }
}
