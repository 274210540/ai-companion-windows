import 'package:companion/memory_graph.dart';
import 'package:companion/sky_motion.dart';
import 'package:companion/store.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderCustomPaint;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

Record _memory(int id, {String? type, String? label, String? body}) => {
  'id': id,
  'type': type ?? memoryTypes[(id - 1) % memoryTypes.length],
  'label': label ?? '记忆 $id',
  'body': body ?? '星空旅行，记录 $id',
};

Widget _host(
  List<Record> memories, {
  int? selectedId,
  ValueChanged<Record>? onOpen,
  VoidCallback? onResetSelection,
  bool reduceMotion = true,
  double width = 720,
  double height = 440,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          height: height,
          child: MemoryGraph(
            partnerName: '阿沐',
            memories: memories,
            onOpen: onOpen ?? (_) {},
            selectedId: selectedId,
            onResetSelection: onResetSelection,
            avatar: const Icon(Icons.face, key: ValueKey('partner-avatar')),
          ),
        ),
      ),
    ),
  ),
);

Rect _node(WidgetTester tester, int id) {
  final paint = find.byWidgetPredicate(
    (widget) =>
        widget is CustomPaint && widget.painter?.semanticsBuilder != null,
  );
  final render = tester.renderObject<RenderCustomPaint>(paint);
  final semantics = render.painter!.semanticsBuilder!(render.size);
  final rect = semantics.singleWhere((node) => node.key == ValueKey(id)).rect;
  return rect.shift(render.localToGlobal(Offset.zero));
}

void main() {
  testWidgets(
    'orbits pause on hover, stay clickable and resume without jumping',
    (tester) async {
      Record? selected;
      await tester.pumpWidget(
        SkyMotion(
          child: _host(
            [_memory(2), _memory(4)],
            reduceMotion: false,
            onOpen: (record) => selected = record,
          ),
        ),
      );
      final start = _node(tester, 2).center;
      await tester.pump(const Duration(seconds: 5));
      final moved = _node(tester, 2).center;
      expect((moved - start).distance, greaterThan(3));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: moved);
      await mouse.moveTo(moved);
      await tester.pump();
      final other = _node(tester, 4).center;
      await tester.pump(const Duration(seconds: 12));
      expect(_node(tester, 2).center, moved);
      expect(_node(tester, 4).center, other);
      await mouse.down(moved);
      await mouse.up();
      await tester.pump();
      expect(selected?['id'], 2);
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump(const Duration(milliseconds: 100));
      final resumed = (_node(tester, 2).center - moved).distance;
      expect(resumed, inExclusiveRange(0, 2));
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('reduced motion keeps the orbit static', (tester) async {
    await tester.pumpWidget(SkyMotion(child: _host([_memory(4)])));
    final start = _node(tester, 4);
    await tester.pump(const Duration(seconds: 6));
    expect(_node(tester, 4), start);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('relationship lines retain their reasons and bound dense neighbors', () {
    const memories = <Record>[
      {'label': '饮品', 'body': '我喜欢茉莉花茶。'},
      {'label': '饮品', 'body': '家里常备燕麦奶。'},
      {'label': '', 'body': '雨天会去公园散步。'},
      {'label': '', 'body': '茉莉花茶适合慢慢喝。'},
      {'label': '', 'body': '今天刚买了新的充电线。'},
    ];
    expect(memoryGraphLinks(memories), [(from: 0, to: 1), (from: 0, to: 3)]);
    expect(memoryRelationReason(memories[0], memories[1]), '同标签');
    expect(memoryRelationReason(memories[0], memories[3]), '正文相似');
    expect(memoryRelationReason(memories[0], memories[4]), isNull);

    final dense = List.generate(
      500,
      (index) => _memory(index + 1, label: '同名'),
    );
    final links = memoryGraphLinks(dense);
    final degree = List.filled(dense.length, 0);
    for (final link in links) {
      degree[link.from]++;
      degree[link.to]++;
    }
    expect(degree, everyElement(lessThanOrEqualTo(4)));
    expect(links.length, greaterThan(500));
  });

  testWidgets('camera rotates, zooms at the cursor and selects a node', (
    tester,
  ) async {
    final memories = [_memory(1), _memory(2)];
    Record? selected;
    await tester.pumpWidget(
      _host(memories, onOpen: (record) => selected = record),
    );
    final viewport = tester.getRect(find.byType(MemoryGraph));
    final before = _node(tester, 2);

    await tester.dragFrom(
      viewport.topLeft + const Offset(45, 50),
      const Offset(115, 55),
    );
    await tester.pump();
    expect((_node(tester, 2).center - before.center).distance, greaterThan(4));
    await tester.tap(find.byTooltip('重置视角'));
    await tester.pump();
    expect(_node(tester, 2), before);

    final pointer = before.center + const Offset(12, 12);
    tester.binding.handlePointerEvent(
      PointerScrollEvent(position: pointer, scrollDelta: const Offset(0, -180)),
    );
    await tester.pump();
    final zoomed = _node(tester, 2);
    final oldRay = before.center - pointer;
    final newRay = zoomed.center - pointer;
    expect(newRay.distance, greaterThan(oldRay.distance));
    expect(newRay.dx / newRay.dy, moreOrLessEquals(oldRay.dx / oldRay.dy));

    await tester.tapAt(zoomed.center);
    expect(selected?['id'], 2);

    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    const pan = Offset(24, 21);
    await mouse.down(viewport.topLeft + const Offset(50, 90));
    await mouse.moveBy(pan);
    await mouse.up();
    await tester.pump();
    expect(_node(tester, 2).center - zoomed.center, pan);
  });

  testWidgets('filtering and editing leave the surviving node in place', (
    tester,
  ) async {
    final memories = List.generate(10, (index) => _memory(index + 1));
    await tester.pumpWidget(_host(memories));
    final before = _node(tester, 5);
    final updated = _memory(5, label: '已编辑', body: '编辑后的内容');
    await tester.pumpWidget(_host([updated]));
    expect(_node(tester, 5), before);
  });

  testWidgets('recenters selected nodes and the avatar returns to overview', (
    tester,
  ) async {
    var resets = 0;
    await tester.pumpWidget(
      _host([_memory(4)], selectedId: 4, onResetSelection: () => resets++),
    );
    final viewport = tester.getRect(find.byType(MemoryGraph));
    final focusIcon = find.byIcon(LucideIcons.locate);
    for (var tab = 0; tab < 8; tab++) {
      if (Focus.of(tester.element(focusIcon)).hasPrimaryFocus) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(Focus.of(tester.element(focusIcon)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect((_node(tester, 4).center - viewport.center).distance, lessThan(1));
    await tester.tap(find.byTooltip('重置视角'));
    await tester.pump();
    final avatar = find.byKey(const ValueKey('partner-avatar'));
    expect(tester.getCenter(avatar), viewport.center);
    expect(tester.getCenter(find.text('阿沐')).dx, viewport.center.dx);
    expect(
      tester.getTopLeft(find.text('阿沐')).dy,
      greaterThan(viewport.center.dy),
    );
    await tester.tap(avatar);
    expect(resets, 1);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('回到全景'));
    expect(resets, 2);
    expect(find.text('1 条记忆'), findsOneWidget);
  });

  testWidgets('focus animates when reduced motion is disabled', (tester) async {
    await tester.pumpWidget(
      _host([_memory(4)], selectedId: 4, reduceMotion: false),
    );
    final viewport = tester.getRect(find.byType(MemoryGraph));
    final original = _node(tester, 4).center;
    await tester.tap(find.byTooltip('聚焦选中'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final during = _node(tester, 4).center;
    expect((during - original).distance, greaterThan(1));
    expect((during - viewport.center).distance, greaterThan(1));
    await tester.pumpAndSettle();
    expect((_node(tester, 4).center - viewport.center).distance, lessThan(1));
  });

  testWidgets('all five category clusters are clickable in a narrow graph', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(List.generate(500, (index) => _memory(index + 1)), width: 360),
    );
    for (final type in memoryTypes) {
      expect(find.byTooltip('展开$type轨道').hitTestable(), findsOneWidget);
    }
  });

  testWidgets('shallow viewport spreads planets beyond the central avatar', (
    tester,
  ) async {
    Record? selected;
    await tester.pumpWidget(
      _host(
        List.generate(9, (index) => _memory(index + 1)),
        width: 674,
        height: 151,
        onOpen: (record) => selected = record,
      ),
    );
    final viewport = tester.getRect(find.byType(MemoryGraph));
    final avatar = tester.getRect(find.byTooltip('回到全景'));
    final planets = [for (var id = 1; id <= 9; id++) _node(tester, id).center];
    expect(planets.every(viewport.contains), isTrue);
    expect(planets.any(avatar.contains), isFalse);
    expect(planets[4].dx - planets[3].dx, greaterThan(viewport.width * .6));
    await tester.tapAt(planets[1]);
    expect(selected?['id'], 2);
  });

  for (final count in [10, 100, 500]) {
    testWidgets('lays out $count memories and completes a camera drag', (
      tester,
    ) async {
      final memories = List.generate(count, (index) => _memory(index + 1));
      final timer = Stopwatch()..start();
      await tester.pumpWidget(_host(memories));
      final firstPump = timer.elapsedMilliseconds;
      final cluster = find.byTooltip('展开基本信息轨道');
      if (count > 10) {
        expect(tester.binding.hasScheduledFrame, isTrue);
        expect(cluster, findsOneWidget);
        await tester.tap(cluster);
        await tester.pump();
        expect(cluster, findsNothing);
      } else {
        expect(cluster, findsNothing);
      }
      final graph = find.byType(MemoryGraph);
      final before = _node(tester, 1);
      final mouse = await tester.startGesture(
        tester.getTopLeft(graph) + const Offset(36, 90),
        kind: PointerDeviceKind.mouse,
      );
      final dragFrames = <int>[];
      for (var frame = 0; frame < 12; frame++) {
        timer.reset();
        await mouse.moveBy(const Offset(6, 3));
        await tester.pump(const Duration(milliseconds: 16));
        dragFrames.add(timer.elapsedMicroseconds);
      }
      await mouse.up();
      expect(
        (_node(tester, 1).center - before.center).distance,
        greaterThan(4),
      );
      await tester.pumpAndSettle();
      dragFrames.sort();
      // Debug widget-harness timings, including tester input dispatch and pumping.
      // ignore: avoid_print
      print(
        '$count memories: first pump ${firstPump}ms, drag frame '
        'median ${dragFrames[6] / 1000}ms, max ${dragFrames.last / 1000}ms',
      );
    });
  }

  testWidgets('empty universe retains its center and remains usable', (
    tester,
  ) async {
    await tester.pumpWidget(_host([]));
    expect(find.text('0 条记忆'), findsOneWidget);
    expect(find.byTooltip('聚焦选中'), findsNothing);
    await tester.tap(find.byTooltip('重置视角'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
