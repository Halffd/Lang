import 'package:flutter/material.dart';

import 'package:lang/utils/font_scale.dart';

/// One entry in the settings section tree.
class SettingsTreeNode {
  final String id;
  final String label;
  final IconData icon;

  const SettingsTreeNode({
    required this.id,
    required this.label,
    required this.icon,
  });
}

/// A group of settings sections, shown as a tree node in the sidebar.
class SettingsTreeGroup {
  final String id;
  final String label;
  final IconData icon;
  final List<SettingsTreeNode> sections;

  const SettingsTreeGroup({
    required this.id,
    required this.label,
    required this.icon,
    required this.sections,
  });
}

/// The settings section tree, with a filter box on top.
///
/// The settings screen is a long flat list; this sidebar names its
/// sections, groups them, and jumps to the one the user picks, so a
/// setting can be found without scrolling the whole page. Typing in the
/// box narrows the tree to matching sections.
class SettingsTreeSidebar extends StatefulWidget {
  const SettingsTreeSidebar({
    super.key,
    required this.groups,
    required this.selectedId,
    required this.onSelected,
    this.width = 264,
  });

  final List<SettingsTreeGroup> groups;
  final String? selectedId;
  final ValueChanged<String> onSelected;
  final double width;

  @override
  State<SettingsTreeSidebar> createState() => _SettingsTreeSidebarState();
}

class _SettingsTreeSidebarState extends State<SettingsTreeSidebar> {
  final _filterController = TextEditingController();
  String _filter = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<SettingsTreeGroup> get _visibleGroups {
    final query = _filter.trim().toLowerCase();
    if (query.isEmpty) return widget.groups;
    return [
      for (final group in widget.groups)
        if (group.label.toLowerCase().contains(query))
          group
        else ...[
          SettingsTreeGroup(
            id: group.id,
            label: group.label,
            icon: group.icon,
            sections: [
              for (final s in group.sections)
                if (s.label.toLowerCase().contains(query)) s,
            ],
          ),
        ],
    ].where((g) => g.sections.isNotEmpty).toList();
  }

  @override
  Widget build(BuildContext context) {
    final groups = _visibleGroups;
    return SizedBox(
      width: widget.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextField(
              controller: _filterController,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Find a setting',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _filter.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 16),
                        onPressed: () {
                          _filterController.clear();
                          setState(() => _filter = '');
                        },
                      ),
              ),
              onChanged: (v) => setState(() => _filter = v),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: groups.length,
              itemBuilder: (context, groupIndex) {
                final group = groups[groupIndex];
                return _GroupTile(
                  group: group,
                  selectedId: widget.selectedId,
                  onSelected: (id) {
                    widget.onSelected(id);
                    setState(() => _filter = '');
                    _filterController.clear();
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupTile extends StatelessWidget {
  const _GroupTile({
    required this.group,
    required this.selectedId,
    required this.onSelected,
  });

  final SettingsTreeGroup group;
  final String? selectedId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, top: 8, bottom: 2),
          child: Row(
            children: [
              Icon(group.icon, size: 15, color: theme.colorScheme.outline),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  group.label,
                  style: TextStyle(
                    fontSize: fs(context, 11),
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final section in group.sections)
          ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            selected: section.id == selectedId,
            leading: Icon(section.icon, size: 17),
            title: Text(
              section.label,
              style: TextStyle(fontSize: fs(context, 12)),
            ),
            onTap: () => onSelected(section.id),
          ),
      ],
    );
  }
}
