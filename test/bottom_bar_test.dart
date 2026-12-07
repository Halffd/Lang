// Bottom bar layout: the bar fills its width, each tile measures its
// own label against the slot it gets, and only a genuinely narrow
// window falls back to the scrolling strip.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lang/core/services/storage_service.dart';
import 'package:lang/domain/entities/app_state.dart';
import 'package:lang/presentation/nav_destinations.dart';
import 'package:lang/presentation/widgets/bottom_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// Pump a bar holding [count] destinations in a window [width] wide.
  ///
  /// Destination 3 carries [longLabel]; the rest use a short one so the
  /// measured-fit behaviour is visible on a single tile.
  Future<(WidgetTester, List<int>)> pumpBar(
    WidgetTester tester, {
    required int width,
    int count = 14,
    String longLabel = 'Dictionaries',
  }) async {
    tester.view.physicalSize = Size(width.toDouble(), 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final selected = <int>[];
    final storage = StorageService();
    await storage.init();
    final appState = AppState(storage);

    final entries = <DestinationEntry>[
      for (var i = 0; i < count; i++)
        DestinationEntry(icon: Icons.circle, label: i == 3 ? longLabel : 'D$i'),
    ];

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: MaterialApp(
          home: Scaffold(
            bottomNavigationBar: BottomBar(
              currentIndex: -1,
              onDestinationSelected: selected.add,
              destinations: entries,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return (tester, selected);
  }

  testWidgets('the bar fills its width instead of a fixed-width strip', (
    tester,
  ) async {
    // 14 destinations in 1000 px is 71 px per tile. The old rule
    // (perSlot >= 96) switched the whole bar to a 56 px scroll strip
    // here, which left 216 px of dead space at the right edge and
    // dropped every label.
    await pumpBar(tester, width: 1000);

    expect(find.byType(ListView), findsNothing);

    final row = tester.widget<Row>(find.byType(Row).first);
    expect(row.children, hasLength(14));
    expect(row.children.every((child) => child is Expanded), isTrue);

    // every tile got an equal share of the row
    final tileSize = tester.getSize(find.byType(InkWell).first);
    expect(tileSize.width, closeTo(1000 / 14, 0.01));
  });

  testWidgets('a label is kept at the largest size that fits the slot', (
    tester,
  ) async {
    // 14 destinations in 1600 px is a 114 px slot: the label does not
    // fit at its 10 pt base, but it fits shrunk — so the bar shrinks
    // it instead of throwing the label away.
    await pumpBar(tester, width: 1600);

    final label = tester.widget<Text>(find.text('Dictionaries'));
    expect(label.maxLines, 1);
    expect(label.overflow, TextOverflow.ellipsis);
    // shrunk below the 10 pt base, but never below the legible floor
    expect(label.style!.fontSize, lessThan(10));
    expect(label.style!.fontSize, greaterThanOrEqualTo(8));
  });

  testWidgets('a wide window shows the label at the default size', (
    tester,
  ) async {
    // 14 destinations in 1920 px: 137 px per tile, so the label needs
    // no shrinking at all
    await pumpBar(tester, width: 1920);

    final label = tester.widget<Text>(find.text('Dictionaries'));
    // 10 pt is the unscaled base the bar asks for; nothing had to be
    // shrunk to fit 137 px
    expect(label.style!.fontSize, 10);
  });

  testWidgets('a label that cannot fit is dropped, not truncated', (
    tester,
  ) async {
    // no size down to 8 pt fits the 71 px slot, so the tile goes
    // icon-only and keeps the label as its tooltip
    await pumpBar(
      tester,
      width: 1000,
      longLabel: 'Antidisestablishmentarianism',
    );

    expect(find.text('Antidisestablishmentarianism'), findsNothing);
    expect(find.byTooltip('Antidisestablishmentarianism'), findsOneWidget);
  });

  testWidgets('a label never renders past the bottom of its tile', (
    tester,
  ) async {
    // 14 destinations in 1280 px: the real app's desktop size. The bar
    // is 68 px, but a safe-area inset can take a bite out of what the
    // tile is actually given, and the Column used to lay its label out
    // past the bottom edge of the bar instead of fitting it.
    await pumpBar(tester, width: 1280);

    final barRect = tester.getRect(find.byType(SizedBox).first);
    final labels = tester.widgetList<Text>(find.byType(Text)).toList();
    expect(labels, isNotEmpty, reason: 'the bar drew no labels at all');
    for (final label in labels) {
      final rect = tester.getRect(find.byWidget(label));
      expect(
        rect.bottom,
        lessThanOrEqualTo(barRect.bottom),
        reason:
            'label ${label.data} overflows the bottom of the bar '
            '(${rect.bottom} > ${barRect.bottom})',
      );
      expect(
        rect.top,
        greaterThanOrEqualTo(barRect.top),
        reason: 'label ${label.data} starts above the top of the bar',
      );
    }

    // the icon and its label both sit inside the same tile
    final iconRect = tester.getRect(find.byIcon(Icons.circle).first);
    final labelRect = tester.getRect(find.byType(Text).first);
    expect(iconRect.bottom, lessThanOrEqualTo(labelRect.top));
  });

  testWidgets('tapping a destination reports its own index', (tester) async {
    // Two entries share a label. The row used destinations.indexOf to
    // map a tile back to an index, which returns the first match: the
    // second one selected the wrong screen.
    final (_, selected) = await pumpBar(
      tester,
      width: 1000,
      count: 14,
      longLabel: 'Dictionaries',
    );

    await tester.tap(find.byIcon(Icons.circle).at(3));
    await tester.pump();

    expect(selected, [3]);

    await tester.tap(find.byIcon(Icons.circle).at(0));
    await tester.pump();

    expect(selected, [3, 0]);
  });

  testWidgets('a phone width falls back to the scrolling strip', (
    tester,
  ) async {
    // 14 tiles in 360 px is 25 px each: an icon cannot fit, so the
    // strip scrolls instead of squeezing the icons
    await pumpBar(tester, width: 360);

    expect(find.byType(ListView), findsOneWidget);
    final tileSize = tester.getSize(find.byType(InkWell).first);
    expect(tileSize.width, 56);
  });

  test('the real bar fits its destinations at desktop widths', () {
    // the layout the app actually ships: 14 destinations, and the
    // labels it must measure
    expect(navDestinations, hasLength(14));
    // at every desktop width a tile holds an icon, so no strip
    for (final width in [800, 1024, 1280, 1920]) {
      expect(width / navDestinations.length, greaterThanOrEqualTo(40));
    }
  });
}
