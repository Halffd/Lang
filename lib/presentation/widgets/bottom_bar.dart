import 'package:flutter/material.dart';

import 'package:lang/utils/font_scale.dart';
import 'package:lang/utils/screen_size.dart';

/// Smallest label size the bar will shrink a label to before dropping
/// it. Below this the glyphs are no longer legible on a phone.
const double _minLabelSize = 8;

/// Largest label size, so a zoomed-out UI factor cannot make the label
/// taller than the tile's share of the 68 px bar.
const double _maxLabelSize = 14;

/// Horizontal gutter each tile keeps either side of its label.
const double _tileGutter = 8;

/// Below this slot width a tile cannot hold even an icon, so the bar
/// falls back to the scrolling strip (phone widths).
const double _minSlotWidth = 40;

/// Standard bar height: room for the icon, its gap and one label line at
/// [_maxLabelSize], plus the tile's vertical padding.
const double _barHeight = 68.0;

/// The gap between an icon and its label.
const double _iconLabelGap = 3;

/// An icon that shares the tile's height with its label rides a little
/// tighter than a bare [kToolbarHeight] icon would.
const double _tileIconSize = 24;

/// Bottom bar for the app's top-level sections.
///
/// The bar always fills its width: each destination takes an equal
/// share of the row, so a narrow window shrinks the tiles rather than
/// switching to a fixed-width strip with dead space beside it. Each
/// tile measures its own label at the user's font scale and keeps it at
/// the largest size that fits the slot; a label that does not fit even
/// at [_minLabelSize] is dropped and the label stays as the tooltip.
class BottomBar extends StatelessWidget {
  const BottomBar({
    super.key,
    required this.currentIndex,
    required this.onDestinationSelected,
    required this.destinations,
  });

  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<DestinationEntry> destinations;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: SafeArea(
        top: false,
        // The tile's minimum height (icon + gap + one label line, plus the
        // tile's own vertical padding) is what keeps a label inside the
        // bar. The old fixed SizedBox was measured against the whole bar,
        // so a safe-area inset took a bite out of it and the label was
        // drawn past the bottom edge: 14 destinations left only 46 px of
        // the 68 px bar for the content.
        child: SizedBox(
          height: ScreenSize.isCompact(context) ? 56.0 : _barHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final perSlot = constraints.maxWidth / destinations.length;
              if (perSlot < _minSlotWidth) {
                return _buildScrollStrip(context);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // the loop index, not indexOf: indexOf is quadratic
                  // over the whole list per tile and returns the first
                  // match when two destinations render the same label
                  for (var index = 0; index < destinations.length; index++)
                    Expanded(
                      child: _DestinationTile(
                        entry: destinations[index],
                        selected: index == currentIndex,
                        onTap: () => onDestinationSelected(index),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Phone layout: one fixed-width icon-only tile per destination,
  /// scrolled horizontally.
  Widget _buildScrollStrip(BuildContext context) {
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      itemCount: destinations.length,
      itemBuilder: (context, index) {
        return SizedBox(
          width: 56,
          child: _DestinationTile(
            entry: destinations[index],
            selected: index == currentIndex,
            onTap: () => onDestinationSelected(index),
          ),
        );
      },
    );
  }
}

/// Destination shown in [BottomBar].
class DestinationEntry {
  const DestinationEntry({required this.icon, required this.label});

  final IconData icon;
  final String label;
}

/// Single destination button inside [BottomBar].
class _DestinationTile extends StatelessWidget {
  const _DestinationTile({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final DestinationEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // the user's zoom factor decides the starting size; the tile then
    // shrinks the label as far as the slot allows
    final baseSize = fs(context, 10).clamp(_minLabelSize, _maxLabelSize);
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelSize = _fittedLabelSize(
          context,
          entry.label,
          baseSize,
          constraints.maxWidth,
        );
        final color = selected
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurface.withValues(alpha: 0.55);
        final labelColor = selected
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurface.withValues(alpha: 0.5);
        return Tooltip(
          message: entry.label,
          waitDuration: const Duration(milliseconds: 400),
          child: InkWell(
            onTap: onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(entry.icon, color: color, size: _tileIconSize),
                if (labelSize != null) ...[
                  const SizedBox(height: _iconLabelGap),
                  // Bounded by the slot's height: a Column under a fixed
                  // height lays its label out past the bottom edge rather
                  // than shrinking it, which is how the bar's text came
                  // to overflow the bar itself.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          constraints.maxHeight - _tileIconSize - _iconLabelGap,
                    ),
                    child: FittedBox(
                      fit: BoxFit.contain,
                      child: Text(
                        entry.label,
                        style: TextStyle(
                          fontSize: labelSize,
                          color: labelColor,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// Largest font size in half-point steps from [base] down to
  /// [_minLabelSize] at which [label] still fits [slotWidth], or null
  /// when even the smallest size does not fit.
  ///
  /// Measuring beats guessing a width threshold: "Dictionaries" and
  /// "SRS" are not close in length, and the label is the only thing
  /// that tells the destinations apart once there are fourteen of them.
  static double? _fittedLabelSize(
    BuildContext context,
    String label,
    double base,
    double slotWidth,
  ) {
    if (label.isEmpty) return null;
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      maxLines: 1,
    );
    try {
      // half-point steps: finer is invisible at this size, coarser
      // leaves the space that was available unused
      for (var size = base; size >= _minLabelSize; size -= 0.5) {
        painter.text = TextSpan(
          text: label,
          style: TextStyle(fontSize: size),
        );
        painter.layout();
        if (painter.width <= slotWidth - _tileGutter) return size;
      }
      return null;
    } finally {
      painter.dispose();
    }
  }
}
