import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:lang/core/services/history_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/widgets/clipboard_settings.dart';
import 'package:lang/utils/font_scale.dart';

/// Clipboard: live clipboard history (from the monitor) plus the
/// monitor settings themselves.
///
/// It used to live as a private tab inside the reader screen, which is
/// where it did not belong: the reader is for documents and the
/// browser, and the clipboard is activity history. It is now its own
/// widget so both the history screen and anywhere else can embed it.
class ClipboardHistoryTab extends StatefulWidget {
  const ClipboardHistoryTab({super.key});

  @override
  State<ClipboardHistoryTab> createState() => _ClipboardHistoryTabState();
}

class _ClipboardHistoryTabState extends State<ClipboardHistoryTab> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final appState = context.watch<AppState>();
    final monitoring =
        appState.clipboardAutoSearchMode != ClipboardAutoSearchMode.off;

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          l10n.clipboardLiveHistory,
          style: TextStyle(
            fontSize: fs(context, 14),
            fontWeight: FontWeight.w600,
          ),
        ),
        AnimatedBuilder(
          animation: HistoryService.instance,
          builder: (context, _) {
            if (!monitoring) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(child: Text(l10n.clipboardMonitoringOff)),
              );
            }
            final items = HistoryService.instance.items
                .where((i) => i.category == HistoryCategory.clipboard)
                .toList();
            if (items.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    l10n.noActivityYet,
                    style: TextStyle(
                      fontSize: fs(context, 12),
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ),
                ),
              );
            }
            return Column(
              children: items.map((item) {
                return ListTile(
                  dense: true,
                  leading: item.hasImage
                      ? const Icon(Icons.image)
                      : const Icon(Icons.text_fields),
                  title: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: fs(context, 13)),
                  ),
                  subtitle:
                      item.subtitle != null &&
                          item.subtitle!.length > item.title.length
                      ? Text(
                          item.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs(context, 11)),
                        )
                      : null,
                );
              }).toList(),
            );
          },
        ),
        const Divider(),
        const ClipboardSettings(),
      ],
    );
  }
}
