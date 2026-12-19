import 'dart:math' as math;
import 'dart:ui' show lerpDouble;
import 'dart:ui' as ui show FragmentProgram, FragmentShader, Gradient;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'sky_motion.dart';
import 'store.dart';
import 'theme.dart' as app;

Set<String> _keywords(String body) {
  const common = {
    '我喜',
    '喜欢',
    '我想',
    '想要',
    '我的',
    '我们',
    '他们',
    '觉得',
    '今天',
    '昨天',
    '的是',
    '就是',
    '这个',
    '那个',
    '时候',
    '这样',
    '可以',
    '应该',
  };
  final words = <String>{};
  for (final match in RegExp(
    r'[\u3400-\u9fff]{2,}|[a-z0-9]{3,}',
  ).allMatches(body.toLowerCase())) {
    final text = match.group(0)!;
    if (text.codeUnitAt(0) < 128) {
      words.add(text);
    } else {
      for (var index = 0; index + 1 < text.length; index++) {
        words.add(text.substring(index, index + 2));
      }
    }
  }
  return words.difference(common);
}

class _Terms {
  _Terms(this.row)
    : label = (row['label'] as String? ?? '').trim().toLowerCase();

  final Record row;
  final String label;
  late final words = _keywords(row['body'] as String? ?? '');

  String? relationTo(_Terms other) {
    if (label.isNotEmpty && label == other.label) return '同标签';
    final a = words;
    final b = other.words;
    if (a.length < 3 || b.length < 3) return null;
    final (smaller, larger) = a.length < b.length ? (a, b) : (b, a);
    if (smaller.length * 3 < larger.length) return null;
    var common = 0;
    for (final word in smaller) {
      if (larger.contains(word)) common++;
    }
    return common >= 3 && common * 3 >= a.length + b.length - common
        ? '正文相似'
        : null;
  }
}

String? memoryRelationReason(Record a, Record b) =>
    _Terms(a).relationTo(_Terms(b));

typedef _Link = ({int from, int to, String reason});

List<({int from, int to})> memoryGraphLinks(List<Record> memories) {
  final relations = _Relations(memories);
  while (relations.advance()) {}
  return relations.links.map((link) => (from: link.from, to: link.to)).toList();
}

class _Relations {
  _Relations(List<Record> records)
    : _terms = records.map(_Terms.new).toList(growable: false),
      _degree = List.filled(records.length, 0);

  static const _maxNeighbors = 4;
  final List<_Terms> _terms;
  final List<int> _degree;
  final links = <_Link>[];
  int _from = 0;
  int _to = 1;

  bool advance({int? timeBudgetMicros}) {
    final timer = timeBudgetMicros == null ? null : (Stopwatch()..start());
    for (var pair = 0; _from < _terms.length - 1 && pair < 3200; pair++) {
      if (pair % 32 == 0 &&
          timer != null &&
          timer.elapsedMicroseconds >= timeBudgetMicros!) {
        return true;
      }
      if (_to == _terms.length || _degree[_from] == _maxNeighbors) {
        _to = ++_from + 1;
        continue;
      }
      final to = _to++;
      if (_degree[to] == _maxNeighbors) continue;
      final reason = _terms[_from].relationTo(_terms[to]);
      if (reason != null) {
        _degree[_from]++;
        _degree[to]++;
        links.add((from: _from, to: to, reason: reason));
      }
    }
    return _from < _terms.length - 1;
  }
}

typedef _Point = ({double x, double y, double z});
typedef _Projection = ({Offset offset, double depth, double scale});
typedef _View = ({double yaw, double pitch, double zoom, Offset pan});

const _turn = 2 * math.pi;
const _home = (yaw: .13, pitch: -.12, zoom: 1.0, pan: Offset.zero);

class _Orbit {
  _Orbit(this.index, this.radius, this.inclination, this.angle) {
    ring = List.generate(145, (step) => at(step * _turn / 144));
    anchor = at(const [2.67, .30, 2.92, .63, 3.80][index]);
  }

  final int index;
  final double radius, inclination, angle;
  Color get color => app.orbitColors[index];
  late final core = const [
    Color(0xff8cf2e2),
    Color(0xffffd5a1),
    Color(0xff8ad4ff),
    Color(0xffffb7d5),
    Color(0xffcec4ff),
  ][index];
  late final deep = const [
    Color(0xff12485b),
    Color(0xff6e383c),
    Color(0xff163675),
    Color(0xff5e2854),
    Color(0xff332b6b),
  ][index];
  late final rim = const [
    Color(0xffd8fff8),
    Color(0xfffff2dc),
    Color(0xffe3f5ff),
    Color(0xffffeaf3),
    Color(0xfff0ecff),
  ][index];
  late final globe = RadialGradient(
    center: const Alignment(-.46, -.55),
    radius: .9,
    colors: [rim, core, deep, core],
    stops: const [0, .28, .78, 1],
  ).createShader(const Rect.fromLTWH(-1, -1, 2, 2));
  late final glow = RadialGradient(
    colors: [color.withValues(alpha: .43), color.withValues(alpha: 0)],
    stops: const [.22, 1],
  ).createShader(const Rect.fromLTWH(-2.7, -2.7, 5.4, 5.4));
  late final double _tiltSin = math.sin(angle);
  late final double _tiltCos = math.cos(angle);
  late final double _vertical = math.cos(inclination);
  late final double _depth = math.sin(inclination);
  late final List<_Point> ring;
  late final _Point anchor;
  String get title => memoryTypes[index];

  _Point at(double azimuth, [double band = 0]) {
    final distance = radius + band;
    final x = distance * math.cos(azimuth);
    final y = distance * math.sin(azimuth);
    final screenY = y * _vertical;
    return (
      x: x * _tiltCos - screenY * _tiltSin,
      y: x * _tiltSin + screenY * _tiltCos,
      z: y * _depth,
    );
  }
}

final _orbits = [
  _Orbit(0, 98, .81, -.29),
  _Orbit(1, 142, .98, .16),
  _Orbit(2, 185, .67, -.15),
  _Orbit(3, 228, .91, .25),
  _Orbit(4, 269, .69, -.08),
];

class _Node {
  _Node(this.row, this.orbit)
    : id = row['id'] as int,
      title = _title(row),
      pinned = row['pinned'] == 1,
      pending = row['state'] == 'pending',
      shared = row['shared_from'] as String?;

  final Record row;
  final _Orbit orbit;
  final int id;
  final String title;
  final bool pinned, pending;
  final String? shared;
  late final _phase = (id * 0x9e3779b1 & 0xFFFFFFFF) * _turn / 0x100000000;

  _Point position(double seconds) {
    // All planets on one track keep their spacing. Outer tracks take longer.
    final period = 160 + orbit.index * 50;
    return orbit.at(_phase + _turn * (seconds % period) / period);
  }

  static String _title(Record row) {
    final label = (row['label'] as String? ?? '').trim();
    if (label.isNotEmpty) return label;
    final body = (row['body'] as String? ?? '').replaceAll(RegExp(r'\s+'), ' ');
    return body.isEmpty ? '记忆' : body;
  }
}

class _Scene {
  _Scene(this.records) : relations = _Relations(records) {
    for (final record in records) {
      final index = math.max(
        0,
        memoryTypes.indexOf(record['type'] as String? ?? ''),
      );
      final node = _Node(record, _orbits[index]);
      nodes.add(node);
      byId[node.id] = node;
      counts[index]++;
    }
  }

  final List<Record> records;
  final _Relations relations;
  final nodes = <_Node>[];
  final byId = <int, _Node>{};
  final counts = List.filled(_orbits.length, 0);

  bool hasSameRecords(List<Record> other) {
    if (identical(records, other)) return true;
    if (records.length != other.length) return false;
    for (var i = 0; i < records.length; i++) {
      if (!mapEquals(records[i], other[i])) return false;
    }
    return true;
  }
}

class _Camera {
  _Camera(_View view)
    : _cy = math.cos(view.yaw),
      _sy = math.sin(view.yaw),
      _cp = math.cos(view.pitch),
      _sp = math.sin(view.pitch);

  static const _distance = 940;
  final double _cy, _sy, _cp, _sp;

  _Projection project(_Point point) {
    final x = _cy * point.x + _sy * point.z;
    final z = _cy * point.z - _sy * point.x;
    final y = _cp * point.y - _sp * z;
    final depth = _sp * point.y + _cp * z;
    final scale = _distance / (_distance - depth);
    return (offset: Offset(x, y) * scale, depth: depth, scale: scale);
  }
}

typedef _ScreenNode = ({
  _Node node,
  Offset center,
  double depth,
  double radius,
});

class _Frame {
  _Frame({
    required this.scene,
    required this.size,
    required this.view,
    required this.seconds,
    required int? expanded,
    required this.selected,
    required this.hovered,
    required this.highlightMatches,
  }) : camera = _Camera(view),
       origin = originFor(size) + view.pan,
       scale = fitFor(size) * view.zoom {
    for (final orbit in _orbits) {
      final count = scene.counts[orbit.index];
      if (count == 0 || orbit.index == expanded) continue;
      final capacity = math.max(10, (scale.dx * orbit.radius / 8).floor());
      if (view.zoom < .75 || count > capacity) aggregated.add(orbit.index);
    }

    final active = selected ?? hovered;
    if (active != null) {
      for (final link in scene.relations.links) {
        final from = scene.nodes[link.from].id;
        final to = scene.nodes[link.to].id;
        if (from == active) neighbors[to] = link.reason;
        if (to == active) neighbors[from] = link.reason;
      }
    }

    final visible = (Offset.zero & size).inflate(9);
    final centerRadius = avatarDiameter / 2 + 1;
    final magnification = math.sqrt(view.zoom);
    for (final node in scene.nodes) {
      if (aggregated.contains(node.orbit.index) &&
          node.id != active &&
          !neighbors.containsKey(node.id)) {
        continue;
      }
      final point = camera.project(node.position(seconds));
      final center = screenOffset(point.offset);
      if (!visible.contains(center) ||
          (center - origin).distanceSquared < centerRadius * centerRadius) {
        continue;
      }

      final emphasized = node.id == selected || node.id == hovered;
      final density = scene.counts[node.orbit.index];
      final base = density > 10 ? 5.4 : (size.height * .036).clamp(9.0, 22.0);
      final radius =
          base *
          (node.pinned ? 1.26 : 1) *
          (emphasized ? 1.2 : 1) *
          (magnification * point.scale).clamp(.64, 2.15);
      nodes.add((
        node: node,
        center: center,
        depth: point.depth,
        radius: radius,
      ));
    }
    nodes.sort((a, b) {
      final depth = a.depth.compareTo(b.depth);
      return depth == 0 ? a.node.id.compareTo(b.node.id) : depth;
    });
    for (final point in nodes) {
      byId[point.node.id] = point;
    }
    _placeClusters();
  }

  final _View view;
  final double seconds;
  final _Scene scene;
  final Size size;
  final _Camera camera;
  final Offset origin;
  final Offset scale;
  final int? selected, hovered;
  final bool highlightMatches;
  final aggregated = <int>{};
  final clusters = <int, Rect>{};
  final neighbors = <int, String>{};
  final nodes = <_ScreenNode>[];
  final byId = <int, _ScreenNode>{};

  static bool compactFor(Size size) => size.height < 240;
  static bool verticalControlsFor(Size size) =>
      size.height >= 128 && compactFor(size);

  static Offset originFor(Size size) => size.center(Offset.zero);

  // Shallow desktop panels need more horizontal scene area at the same camera depth.
  static Offset fitFor(Size size) => Offset(
    ((size.width - (verticalControlsFor(size) ? 92 : 60)) / 574).clamp(
      .18,
      1.62,
    ),
    ((size.height - 36) / 539).clamp(.14, 1.22),
  );

  bool get compact => compactFor(size);
  double get avatarDiameter =>
      compact ? 44 : (size.height * .14).clamp(56.0, 82.0);

  Offset screenOffset(Offset point) =>
      origin + Offset(point.dx * scale.dx, point.dy * scale.dy);

  Offset screen(_Point point) => screenOffset(camera.project(point).offset);

  List<Rect> get overlays => [
    Rect.fromCircle(center: origin, radius: avatarDiameter / 2 + 4),
    const Rect.fromLTWH(12, 8, 278, 24),
    Rect.fromLTWH(size.width - (compact ? 110 : 58), 0, 58, 54),
    if (compact)
      Rect.fromLTWH(8, size.height - 36, 132, 32)
    else
      Rect.fromLTWH(
        origin.dx - 64,
        origin.dy + avatarDiameter / 2 + 5,
        128,
        42,
      ),
    if (verticalControlsFor(size))
      Rect.fromLTWH(size.width - 52, 0, 52, size.height)
    else
      Rect.fromLTWH(
        size.width - (selected == null ? 160 : 208),
        size.height - 60,
        selected == null ? 160 : 208,
        60,
      ),
  ];

  void _placeClusters() {
    final used = overlays;
    for (final id in {selected, hovered}) {
      final point = byId[id];
      if (point != null) {
        used.add(
          Rect.fromCircle(center: point.center, radius: point.radius + 6),
        );
      }
    }
    final area = (Offset.zero & size).deflate(6);
    final width = math.min(108.0, area.width);
    if (width <= 0 || area.height < 32) return;
    for (final index in aggregated) {
      final anchor = screen(_orbits[index].anchor);
      if (!area.inflate(24).contains(anchor)) continue;
      const placements = [
        Offset.zero,
        Offset(0, -42),
        Offset(0, 42),
        Offset(-49, -42),
        Offset(49, -42),
        Offset(-49, 42),
        Offset(49, 42),
        Offset(-68, 0),
        Offset(68, 0),
        Offset(0, -82),
        Offset(0, 82),
      ];
      for (final offset in placements) {
        final at = anchor + offset;
        final box = Rect.fromLTWH(
          (at.dx - width / 2).clamp(area.left, area.right - width),
          (at.dy - 16).clamp(area.top, area.bottom - 32),
          width,
          32,
        );
        if (used.any(box.overlaps)) continue;
        clusters[index] = box;
        used.add(box.inflate(4));
        break;
      }
    }
  }

  _Node? hitAt(Offset position) {
    _Node? nearest;
    var closest = 81.0;
    for (final point in nodes.reversed) {
      final distance = (point.center - position).distanceSquared;
      final radius = point.radius + 2;
      if (distance <= radius * radius) return point.node;
      if (distance < closest) {
        closest = distance;
        nearest = point.node;
      }
    }
    return nearest;
  }
}

class MemoryGraph extends StatefulWidget {
  const MemoryGraph({
    super.key,
    required this.partnerName,
    required this.memories,
    required this.onOpen,
    this.avatar,
    this.selectedId,
    this.highlightMatches = false,
    this.onResetSelection,
    this.immersive = false,
    this.onToggleView,
    this.newlyAddedIds = const {},
    this.autoFocusSelection = false,
  });

  final String partnerName;
  final List<Record> memories;
  final ValueChanged<Record> onOpen;
  final Widget? avatar;
  final int? selectedId;
  final bool highlightMatches;
  final VoidCallback? onResetSelection;
  final bool immersive;
  final VoidCallback? onToggleView;
  final Set<int> newlyAddedIds;
  final bool autoFocusSelection;

  @override
  State<MemoryGraph> createState() => _MemoryGraphState();
}

class _MemoryGraphState extends State<MemoryGraph>
    with TickerProviderStateMixin {
  late final _transition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  )..addListener(_animate);
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _activePulseIds = const {});
      }
    });
  Set<int> _activePulseIds = const {};
  final Set<int> _pulsedOnce = {};
  bool _pulseChecked = false;
  late _Scene _scene;
  _View _view = _home;
  _View _from = _home;
  _View _to = _home;
  int? _expanded;
  int? _hovered;
  final _seconds = ValueNotifier(0.0);
  ValueListenable<double>? _clock;
  double _lastTick = 0;
  bool _pressed = false;
  Offset? _pointer;
  _Frame? _visibleFrame;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final clock = SkyMotion.clockOf(context);
    if (clock != _clock) {
      _clock?.removeListener(_advance);
      _clock = clock;
      _lastTick = clock?.value ?? 0;
      clock?.addListener(_advance);
    }
    if (!_pulseChecked) {
      _pulseChecked = true;
      _triggerNewPulse();
    }
  }

  void _triggerNewPulse() {
    final fresh = widget.newlyAddedIds.difference(_pulsedOnce);
    if (fresh.isEmpty) return;
    _pulsedOnce.addAll(fresh);
    _activePulseIds = fresh;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
      _pulse.value = 0.45;
    } else {
      _pulse.forward(from: 0);
    }
  }

  void _advance() {
    final now = _clock!.value;
    final delta = now - _lastTick;
    _lastTick = now;
    if (_hovered != null ||
        _pressed ||
        _transition.isAnimating ||
        _scene.nodes.isEmpty) {
      return;
    }
    final visible = _visibleFrame;
    if (visible != null &&
        visible.nodes.isEmpty &&
        visible.aggregated.isNotEmpty &&
        visible.aggregated.length ==
            _scene.counts.where((count) => count > 0).length &&
        widget.selectedId == null) {
      return;
    }
    // A planet can reach a stationary cursor without a mouse move event.
    if (_pointer case final position?) {
      final hit = _visibleFrame?.hitAt(position);
      if (hit != null) {
        setState(() => _hovered = hit.id);
        return;
      }
    }
    _seconds.value += delta;
  }

  void _hover(Offset? position) {
    _pointer = position;
    final id = position == null ? null : _visibleFrame?.hitAt(position)?.id;
    if (_hovered != id) setState(() => _hovered = id);
  }

  int? _batch;
  bool _coreHovered = false;
  ui.FragmentShader? _surface;

  @override
  void initState() {
    super.initState();
    _loadScene();
    _loadSurface();
  }

  Future<void> _loadSurface() async {
    try {
      final program = await ui.FragmentProgram.fromAsset('shaders/planet.frag');
      if (!mounted) return;
      final shader = program.fragmentShader();
      setState(() => _surface = shader);
    } catch (error) {
      debugPrint('使用渐变星体：$error');
    }
  }

  @override
  void didUpdateWidget(covariant MemoryGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = !_scene.hasSameRecords(widget.memories);
    if (changed) _loadScene();
    if (widget.partnerName != oldWidget.partnerName ||
        (widget.highlightMatches && changed)) {
      _transition.stop();
      _view = _home;
      _expanded = null;
    }
    if (!setEquals(widget.newlyAddedIds, oldWidget.newlyAddedIds)) {
      _triggerNewPulse();
    }
    if (widget.autoFocusSelection &&
        widget.selectedId != oldWidget.selectedId &&
        widget.selectedId != null) {
      final targetId = widget.selectedId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.selectedId != targetId) return;
        final node = _scene.byId[targetId];
        final size = _visibleFrame?.size;
        if (node != null && size != null && !size.isEmpty) {
          _focus(node, size);
        }
      });
    }
  }

  void _loadScene() {
    if (_batch != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_batch!);
    }
    _scene = _Scene(widget.memories);
    _hovered = null;
    if (_scene.nodes.length < 40) {
      _scene.relations.advance();
      _batch = null;
    } else {
      _queueLinks();
    }
  }

  void _queueLinks() {
    _batch = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _batch = null;
      final count = _scene.relations.links.length;
      final more = _scene.relations.advance(timeBudgetMicros: 3000);
      if (count != _scene.relations.links.length) setState(() {});
      if (more) _queueLinks();
    });
  }

  @override
  void dispose() {
    _clock?.removeListener(_advance);
    _seconds.dispose();
    _surface?.dispose();
    if (_batch != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_batch!);
    }
    _pulse.dispose();
    _transition.dispose();
    super.dispose();
  }

  void _animate() {
    final t = Curves.easeOutCubic.transform(_transition.value);
    setState(() {
      _view = (
        yaw: lerpDouble(_from.yaw, _to.yaw, t)!,
        pitch: lerpDouble(_from.pitch, _to.pitch, t)!,
        zoom: lerpDouble(_from.zoom, _to.zoom, t)!,
        pan: Offset.lerp(_from.pan, _to.pan, t)!,
      );
    });
  }

  void _moveTo(_View target, {int? expand}) {
    _transition.stop();
    setState(() {
      _expanded = expand;
      _hovered = null;
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _view = target);
    } else {
      _from = _view;
      _to = target;
      _transition.forward(from: 0);
    }
  }

  void _drag(Offset delta, {required bool pan}) {
    _transition.stop();
    setState(() {
      _hovered = null;
      _view = pan
          ? (
              yaw: _view.yaw,
              pitch: _view.pitch,
              zoom: _view.zoom,
              pan: _view.pan + delta,
            )
          : (
              yaw: (_view.yaw + delta.dx * .009) % _turn,
              pitch: (_view.pitch - delta.dy * .009).clamp(-1.35, 1.35),
              zoom: _view.zoom,
              pan: _view.pan,
            );
    });
  }

  void _magnify(double factor, Size size, Offset anchor) {
    _transition.stop();
    final zoom = (_view.zoom * factor).clamp(.42, 4.5);
    final fromCenter = anchor - _Frame.originFor(size);
    setState(() {
      _hovered = null;
      _view = (
        yaw: _view.yaw,
        pitch: _view.pitch,
        zoom: zoom,
        pan: fromCenter + (_view.pan - fromCenter) * (zoom / _view.zoom),
      );
    });
  }

  void _scroll(PointerSignalEvent event, Size size) {
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        final factor = math.exp(
          -event.scrollDelta.dy.clamp(-480.0, 480.0) / 560,
        );
        _magnify(factor, size, event.localPosition);
      });
    }
  }

  void _focus(_Node node, Size size) {
    final zoom = math.max(_view.zoom, 1.45);
    final point = _Camera(_view).project(node.position(_seconds.value)).offset;
    final fit = _Frame.fitFor(size);
    _moveTo((
      yaw: _view.yaw,
      pitch: _view.pitch,
      zoom: zoom,
      pan:
          size.center(Offset.zero) -
          _Frame.originFor(size) -
          Offset(point.dx * fit.dx, point.dy * fit.dy) * zoom,
    ), expand: node.orbit.index);
  }

  void _expand(_Orbit orbit, Size size) {
    final desired =
        size.shortestSide * .34 / (_Frame.fitFor(size).dx * orbit.radius);
    _moveTo((
      yaw: _view.yaw,
      pitch: _view.pitch,
      zoom: desired.clamp(1.0, 3.1),
      pan: Offset.zero,
    ), expand: orbit.index);
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(widget.immersive ? 0 : 20),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final selected = _scene.byId[widget.selectedId];
        final still = MediaQuery.disableAnimationsOf(context);
        final drift = still
            ? Offset.zero
            : Offset(
                math.sin(_view.yaw) * 13 + (_view.pan.dx * .035).clamp(-8, 8),
                math.sin(_view.pitch) * 8 + (_view.pan.dy * .035).clamp(-6, 6),
              );
        return Stack(
          children: [
            Positioned.fill(
              left: -22 + drift.dx,
              top: -15 + drift.dy,
              right: -22 - drift.dx,
              bottom: -15 - drift.dy,
              child: const app.SkyBackdrop(universe: true),
            ),
            Positioned.fill(
              child: ValueListenableBuilder<double>(
                valueListenable: _seconds,
                builder: (context, seconds, _) {
                  final frame = _Frame(
                    scene: _scene,
                    seconds: seconds,
                    size: size,
                    view: _view,
                    expanded: _expanded,
                    selected: widget.selectedId,
                    hovered: _hovered,
                    highlightMatches: widget.highlightMatches,
                  );

                  _visibleFrame = frame;
                  return Listener(
                    onPointerDown: (_) => _pressed = true,
                    onPointerUp: (_) => _pressed = false,
                    onPointerCancel: (_) => _pressed = false,
                    onPointerSignal: (event) => _scroll(event, size),
                    onPointerMove: (event) {
                      if (event.kind == PointerDeviceKind.mouse) {
                        _pointer = event.localPosition;
                      }
                      if (event.buttons == kSecondaryMouseButton ||
                          event.buttons == kMiddleMouseButton) {
                        _drag(event.delta, pan: true);
                      }
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (event) => _drag(event.delta, pan: false),
                      onTapUp: (event) {
                        final node = frame.hitAt(event.localPosition);
                        if (node != null) widget.onOpen(node.row);
                      },
                      child: MouseRegion(
                        cursor: _hovered == null
                            ? SystemMouseCursors.grab
                            : SystemMouseCursors.click,
                        onEnter: (event) => _hover(event.localPosition),
                        onHover: (event) => _hover(event.localPosition),
                        onExit: (_) => _hover(null),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(painter: _OrbitPainter(frame)),
                            ),
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _Halo(
                                  frame.origin,
                                  frame.avatarDiameter / 2,
                                  _clock,
                                ),
                              ),
                            ),
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _GraphPainter(
                                  frame,
                                  DefaultTextStyle.of(context).style,
                                  widget.onOpen,
                                ),
                              ),
                            ),
                            _identity(frame),
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _Planets(
                                  frame,
                                  _surface,
                                  pulseIds: _activePulseIds,
                                  pulse: _activePulseIds.isEmpty
                                      ? null
                                      : _pulse,
                                  reducedMotion: still,
                                ),
                              ),
                            ),
                            for (final MapEntry(key: index, value: box)
                                in frame.clusters.entries)
                              _cluster(_orbits[index], box, frame.size),
                            _center(frame),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Positioned(
              top: 12,
              left: 16,
              right: 62,
              child: IgnorePointer(
                child: Text(
                  _clock == null
                      ? '拖动旋转  ·  滚轮缩放  ·  右键平移'
                      : '拖动旋转  ·  滚轮缩放  ·  右键平移  ·  悬停星球暂停',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: app.ink,
                    fontSize: 11,
                    shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                  ),
                ),
              ),
            ),
            if (widget.onToggleView != null)
              Positioned(
                top: 8,
                right: _Frame.compactFor(size) ? 62 : 12,
                child: app.GlassSurface(
                  radius: 12,
                  blur: 16,
                  color: app.glassComposer,
                  child: Material(
                    type: MaterialType.transparency,
                    child: IconButton(
                      tooltip: widget.immersive ? '退出沉浸视图' : '展开记忆宇宙',
                      onPressed: widget.onToggleView,
                      icon: Icon(
                        widget.immersive
                            ? LucideIcons.minimize
                            : LucideIcons.maximize,
                        color: app.ink,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              bottom: 10,
              right: 12,
              child: app.GlassSurface(
                radius: 12,
                blur: 16,
                color: app.glassComposer,
                child: Material(
                  type: MaterialType.transparency,
                  child: Flex(
                    direction: _Frame.verticalControlsFor(size)
                        ? Axis.vertical
                        : Axis.horizontal,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (selected != null)
                        _control(
                          size,
                          '聚焦选中',
                          LucideIcons.locate,
                          () => _focus(selected, size),
                        ),
                      _control(
                        size,
                        '缩小脑图',
                        LucideIcons.minus,
                        () => _magnify(.8, size, size.center(Offset.zero)),
                      ),
                      _control(
                        size,
                        '重置视角',
                        LucideIcons.focus,
                        () => _moveTo(_home),
                      ),
                      _control(
                        size,
                        '放大脑图',
                        LucideIcons.plus,
                        () => _magnify(1.25, size, size.center(Offset.zero)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  void _overview() {
    _moveTo(_home);
    widget.onResetSelection?.call();
  }

  Widget _control(
    Size size,
    String tooltip,
    IconData icon,
    VoidCallback action,
  ) {
    final condensed = _Frame.verticalControlsFor(size);
    final height = ((size.height - 18) / 4).clamp(26.0, 40.0);
    return IconButton(
      tooltip: tooltip,
      onPressed: action,
      color: app.accent,
      icon: Icon(icon, size: 18),
      style: condensed
          ? IconButton.styleFrom(
              padding: EdgeInsets.zero,
              fixedSize: Size(38, height),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
    );
  }

  Widget _center(_Frame frame) {
    final at = frame.origin;
    final diameter = frame.avatarDiameter;
    return Positioned(
      left: at.dx - diameter / 2,
      top: at.dy - diameter / 2,
      width: diameter,
      height: diameter,
      child: MouseRegion(
        onEnter: (_) => setState(() => _coreHovered = true),
        onExit: (_) => setState(() => _coreHovered = false),
        child: AnimatedScale(
          duration: const Duration(milliseconds: 160),
          scale: _coreHovered && _clock != null ? 1.04 : 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: app.moonRing,
              boxShadow: [
                BoxShadow(
                  color: _coreHovered
                      ? const Color(0x9a8cd8ff)
                      : const Color(0x528cd8ff),
                  blurRadius: 18,
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(1.4),
              child: IconButton(
                tooltip: '回到全景',
                onPressed: _overview,
                style: IconButton.styleFrom(
                  foregroundColor: app.ink,
                  backgroundColor: const Color(0xff151e3c),
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(2.5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: CustomPaint(
                  foregroundPainter: const _CoreSheen(),
                  child: ClipOval(
                    child: SizedBox.square(
                      dimension: diameter - 7.8,
                      child: widget.avatar == null
                          ? DecoratedBox(
                              decoration: const BoxDecoration(
                                gradient: RadialGradient(
                                  center: Alignment(-.5, -.4),
                                  radius: 1,
                                  colors: [
                                    Color(0xff528fc2),
                                    Color(0xff3f397c),
                                    Color(0xff101f42),
                                  ],
                                ),
                              ),
                              child: Center(
                                child: Text(
                                  widget.partnerName.characters.firstOrNull ??
                                      '✦',
                                  style: TextStyle(
                                    fontSize: diameter * .39,
                                    color: app.ink,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            )
                          : FittedBox(fit: BoxFit.cover, child: widget.avatar),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _identity(_Frame frame) {
    final at = frame.origin;
    return Positioned(
      left: frame.compact ? 12 : at.dx - 64,
      bottom: frame.compact ? 8 : null,
      top: frame.compact ? null : at.dy + frame.avatarDiameter / 2 + 5,
      width: 128,
      child: Align(
        alignment: frame.compact ? Alignment.centerLeft : Alignment.center,
        child: IgnorePointer(
          child: app.GlassSurface(
            radius: frame.compact ? 20 : 12,
            blur: 12,
            color: const Color(0xab071326),
            edge: app.hairlineStrong,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Flex(
              direction: frame.compact ? Axis.horizontal : Axis.vertical,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.partnerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: app.ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (frame.compact) const SizedBox(width: 7),
                Text(
                  '${_scene.nodes.length} 条记忆',
                  style: const TextStyle(color: app.muted, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cluster(_Orbit orbit, Rect box, Size size) {
    return Positioned.fromRect(
      rect: box,
      child: Tooltip(
        message: '展开${orbit.title}轨道',
        child: OutlinedButton(
          onPressed: () => _expand(orbit, size),
          style: OutlinedButton.styleFrom(
            foregroundColor: orbit.color,
            backgroundColor: app.glassComposer,
            shape: const StadiumBorder(),
            textStyle: Theme.of(context).textTheme.labelSmall
                ?.copyWith(fontSize: 11, fontWeight: FontWeight.w600),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            side: BorderSide(color: orbit.color.withValues(alpha: .34)),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                app.starDot(orbit.color, size: 5),
                const SizedBox(width: 5),
                Text('${orbit.title}  ${_scene.counts[orbit.index]}'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.frame);
  final _Frame frame;

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.frame.view != frame.view ||
      old.frame.size != frame.size ||
      old.frame.scene != frame.scene ||
      !mapEquals(old.frame.clusters, frame.clusters);

  @override
  void paint(Canvas canvas, Size size) {
    final mistRadius = math.max(size.width, size.height) * .46;
    if (mistRadius > 20) {
      final primaryRect = Rect.fromCircle(
        center: frame.origin + Offset(-mistRadius * .16, -mistRadius * .08),
        radius: mistRadius,
      );
      canvas.drawOval(
        primaryRect,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x182B7CE8), Color(0x09164182), Color(0x00081428)],
            stops: [0, .54, 1],
          ).createShader(primaryRect),
      );
      final secondaryRect = Rect.fromCircle(
        center: frame.origin + Offset(mistRadius * .22, mistRadius * .14),
        radius: mistRadius * .78,
      );
      canvas.drawOval(
        secondaryRect,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x13C8C2FF), Color(0x074A3F94), Color(0x00081428)],
            stops: [0, .52, 1],
          ).createShader(secondaryRect),
      );
    }
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final orbit in _orbits) {
      final occupied = frame.scene.counts[orbit.index] > 0;
      final rear = Path();
      final front = Path();
      Offset? previous;
      double previousDepth = 0;
      Path? lastPath;
      for (final point in orbit.ring) {
        final project = frame.camera.project(point);
        final at = frame.screenOffset(project.offset);
        if (previous != null) {
          final path = project.depth + previousDepth >= 0 ? front : rear;
          if (path != lastPath) path.moveTo(previous.dx, previous.dy);
          path.lineTo(at.dx, at.dy);
          lastPath = path;
        }
        previous = at;
        previousDepth = project.depth;
      }
      stroke
        ..color = orbit.color.withValues(alpha: occupied ? .16 : .06)
        ..strokeWidth = .7;
      canvas.drawPath(rear, stroke);
      if (occupied) {
        canvas.drawPath(
          front,
          stroke
            ..color = orbit.color.withValues(alpha: .08)
            ..strokeWidth = 2.6,
        );
      }
      stroke
        ..color = orbit.color.withValues(alpha: occupied ? .42 : .09)
        ..strokeWidth = .9;
      canvas.drawPath(front, stroke);
      if (frame.clusters[orbit.index] case final cluster?) {
        final anchor = frame.screen(orbit.anchor);
        if (!cluster.contains(anchor)) {
          canvas.drawLine(anchor, cluster.center, stroke);
        }
      }
    }
  }
}

void _glint(Canvas canvas, Offset at, double r, Color color) {
  final path = Path()
    ..moveTo(0, -r)
    ..quadraticBezierTo(0, 0, r * .78, 0)
    ..quadraticBezierTo(0, 0, 0, r)
    ..quadraticBezierTo(0, 0, -r * .78, 0)
    ..quadraticBezierTo(0, 0, 0, -r);
  canvas.drawPath(path.shift(at), Paint()..color = color);
}

// Only the halo ticks when the graph is empty or entirely clustered.
class _Halo extends CustomPainter {
  _Halo(this.at, this.r, this.clock) : super(repaint: clock);
  final Offset at;
  final double r;
  final ValueListenable<double>? clock;
  static const _cold = RadialGradient(
    colors: [Color(0x385ac4ff), Color(0x005ac4ff)],
  );
  static const _warm = RadialGradient(
    colors: [Color(0x57ffe8c8), Color(0x297fd8ff), Color(0x007fd8ff)],
    stops: [.35, .67, 1],
  );
  @override
  void paint(Canvas canvas, Size size) {
    final t = clock?.value ?? 0;
    final pulse = 1 + .07 * math.sin(t * _turn / 8);
    canvas.save();
    canvas.translate(at.dx, at.dy);
    for (final (gradient, radius) in [
      (_cold, r * 4.4 * pulse),
      (_warm, r * 2.1 * pulse),
    ]) {
      final rect = Rect.fromCircle(center: Offset.zero, radius: radius);
      canvas.drawOval(
        rect,
        Paint()
          ..blendMode = BlendMode.screen
          ..shader = gradient.createShader(rect),
      );
    }
    final track = Rect.fromCircle(center: Offset.zero, radius: r * 1.36);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .75
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0x968cd8ff), Color(0x27f8fcff), Color(0x878cd8ff)],
      ).createShader(track);
    canvas.drawCircle(Offset.zero, r * 1.16, stroke);
    canvas.drawOval(track, stroke..strokeWidth = .55);
    for (var i = 0; i < 4; i++) {
      _glint(
        canvas,
        Offset.fromDirection((i + .5) * math.pi / 2 - t * _turn / 90, r * 1.36),
        i.isEven ? 4 : 2.6,
        i.isEven ? app.warmGold : app.ink,
      );
    }
    canvas.rotate(-math.pi / 10);
    final ellipse = Rect.fromLTRB(-1.65 * r, -.42 * r, 1.65 * r, .42 * r);
    canvas.drawOval(
      ellipse,
      stroke
        ..strokeWidth = 1.1
        ..shader = const SweepGradient(
          colors: [
            Color(0x9bffe3bb),
            Color(0x258cd8ff),
            Color(0xb78cd8ff),
            Color(0x15ffe3bb),
            Color(0x9bffe3bb),
          ],
        ).createShader(ellipse),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Halo old) =>
      old.at != at || old.r != r || old.clock != clock;
}

class _CoreSheen extends CustomPainter {
  const _CoreSheen();
  @override
  void paint(Canvas canvas, Size size) {
    final disc = Offset.zero & size;
    canvas.drawOval(
      disc,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-.34, -.72),
          radius: .68,
          colors: [Color(0x3cffffff), Color(0x00ffffff)],
        ).createShader(disc),
    );
    canvas.save();
    canvas.clipPath(Path()..addOval(disc));
    canvas.translate(disc.center.dx, disc.center.dy);
    canvas.rotate(-math.pi / 10);
    canvas.drawArc(
      Rect.fromCenter(
        center: Offset(0, size.height * .12),
        width: size.width * 1.65,
        height: size.height * .57,
      ),
      0,
      math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .8
        ..color = const Color(0x4effeac7),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CoreSheen old) => false;
}

class _GraphPainter extends CustomPainter {
  const _GraphPainter(this.frame, this.typography, this.open);
  final _Frame frame;
  final TextStyle typography;
  final ValueChanged<Record> open;

  @override
  void paint(Canvas canvas, Size size) {
    _paintEdges(
      canvas,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
    _paintLabels(canvas, size);
  }

  void _paintEdges(Canvas canvas, Paint stroke) {
    final active = frame.selected ?? frame.hovered;
    for (final link in frame.scene.relations.links) {
      final a = frame.byId[frame.scene.nodes[link.from].id];
      final b = frame.byId[frame.scene.nodes[link.to].id];
      if (a == null || b == null) continue;
      final delta = b.center - a.center;
      if (delta.distanceSquared < 100) continue;
      final emphasized = a.node.id == active || b.node.id == active;
      if (!emphasized && (a.radius < 3 || b.radius < 3)) continue;
      final mid =
          (a.center + b.center) * .5 + Offset(-delta.dy, delta.dx) * .09;
      final path = Path()
        ..moveTo(a.center.dx, a.center.dy)
        ..quadraticBezierTo(mid.dx, mid.dy, b.center.dx, b.center.dy);
      if (emphasized) {
        stroke
          ..color = app.lavender.withValues(alpha: .19)
          ..strokeWidth = 4;
        canvas.drawPath(path, stroke);
      }
      stroke
        ..color = app.lavender.withValues(
          alpha: emphasized ? 1 : (active == null ? .18 : .08),
        )
        ..strokeWidth = emphasized ? 1.4 : .7;
      if (emphasized) {
        stroke.shader = ui.Gradient.linear(
          a.center,
          b.center,
          const [app.lavender, app.accent, Color(0xb69ce6ff)],
          const [0, .5, 1],
        );
      }
      canvas.drawPath(path, stroke);
      stroke.shader = null;
    }
  }

  void _paintLabels(Canvas canvas, Size size) {
    final labels = [...frame.overlays, ...frame.clusters.values];
    final area = (Offset.zero & size).deflate(5);
    for (final id in {
      frame.selected,
      frame.hovered,
      ...frame.neighbors.keys.take(3),
    }) {
      final point = frame.byId[id];
      if (point == null || frame.hitAt(point.center)?.id != id) continue;
      final reason = frame.neighbors[id];
      final text = reason == null
          ? point.node.title
          : '${point.node.title} · $reason';
      _label(canvas, text, point.center, point.node.orbit.color, labels, area);
    }
    for (final orbit in _orbits) {
      if (frame.scene.counts[orbit.index] == 0 ||
          frame.aggregated.contains(orbit.index)) {
        continue;
      }
      final representative = frame.nodes.reversed
          .where((p) => p.node.orbit == orbit)
          .firstOrNull;
      _label(
        canvas,
        orbit.title,
        representative?.center ?? frame.screen(orbit.anchor),
        orbit.color,
        labels,
        area,
        category: true,
      );
    }
  }

  void _label(
    Canvas canvas,
    String title,
    Offset at,
    Color color,
    List<Rect> used,
    Rect area, {
    bool category = false,
  }) {
    final label = TextPainter(
      text: TextSpan(
        text: title,
        style: typography.copyWith(
          color: Color.lerp(color, app.ink, .30),
          fontSize: category ? 11 : 12,
          fontWeight: FontWeight.w600,
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 140);
    final size = Size(label.width + (category ? 23 : 14), label.height + 8);
    final clearance =
        (frame.nodes.where((p) => p.center == at).firstOrNull?.radius ?? 6) +
        10;
    final candidates = [
      at + Offset(clearance, -size.height / 2),
      at - Offset(size.width + clearance, size.height / 2),
      at - Offset(size.width / 2, size.height + clearance),
      at + Offset(-size.width / 2, clearance),
      at + Offset(clearance, clearance),
      at - Offset(size.width + clearance, size.height + clearance),
    ];
    for (final position in candidates) {
      final rect = position & size;
      if (frame.nodes.any(
            (point) => rect.overlaps(
              Rect.fromCircle(center: point.center, radius: point.radius + 3),
            ),
          ) ||
          !area.contains(rect.topLeft) ||
          !area.contains(rect.bottomRight) ||
          used.any(rect.overlaps)) {
        continue;
      }
      used.add(rect.inflate(3));
      final surface = RRect.fromRectAndRadius(rect, const Radius.circular(7));
      canvas.drawRRect(surface, Paint()..color = const Color(0xcc071326));
      canvas.drawRRect(
        surface,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .75
          ..color = color.withValues(alpha: category ? .17 : .52),
      );
      if (category) {
        canvas.drawCircle(
          Offset(rect.left + 8, rect.center.dy),
          2.15,
          Paint()..color = color,
        );
      }
      label.paint(canvas, position + Offset(category ? 15 : 7, 4));
      break;
    }
    label.dispose();
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (final point in frame.nodes.reversed)
          CustomPainterSemantics(
            key: ValueKey(point.node.id),
            rect: Rect.fromCircle(
              center: point.center,
              radius: math.max(9, point.radius + 3),
            ),
            properties: SemanticsProperties(
              label: [
                point.node.title,
                point.node.orbit.title,
                point.node.pending ? '待确认' : '已确认',
                if (point.node.pinned) '已置顶',
                if (point.node.shared case final shared?) '共享自$shared',
              ].join('，'),
              button: true,
              textDirection: TextDirection.ltr,
              selected: point.node.id == frame.selected,
              onTap: () => open(point.node.row),
            ),
          ),
      ];

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) => oldDelegate.frame != frame;
}

class _Planets extends CustomPainter {
  const _Planets(
    this.frame,
    this.surface, {
    this.pulseIds = const {},
    this.pulse,
    this.reducedMotion = false,
  }) : super(repaint: pulse);
  final _Frame frame;
  final ui.FragmentShader? surface;
  final Set<int> pulseIds;
  final Animation<double>? pulse;
  final bool reducedMotion;
  @override
  bool shouldRepaint(_Planets old) =>
      old.frame != frame ||
      old.surface != surface ||
      !setEquals(old.pulseIds, pulseIds) ||
      old.pulse != pulse ||
      old.reducedMotion != reducedMotion;

  @override
  void paint(Canvas canvas, Size size) {
    final mistRadius = math.max(size.width, size.height) * .46;
    if (mistRadius > 20) {
      final primaryRect = Rect.fromCircle(
        center: frame.origin + Offset(-mistRadius * .16, -mistRadius * .08),
        radius: mistRadius,
      );
      canvas.drawOval(
        primaryRect,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x182B7CE8), Color(0x09164182), Color(0x00081428)],
            stops: [0, .54, 1],
          ).createShader(primaryRect),
      );
      final secondaryRect = Rect.fromCircle(
        center: frame.origin + Offset(mistRadius * .22, mistRadius * .14),
        radius: mistRadius * .78,
      );
      canvas.drawOval(
        secondaryRect,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x13C8C2FF), Color(0x074A3F94), Color(0x00081428)],
            stops: [0, .52, 1],
          ).createShader(secondaryRect),
      );
    }
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final fill = Paint();
    for (final node in frame.nodes) {
      _paintNode(canvas, node, fill, stroke);
    }
  }

  void _paintNode(Canvas canvas, _ScreenNode point, Paint fill, Paint stroke) {
    final (:node, :center, :radius, :depth) = point;
    final selected = node.id == frame.selected;
    final hovered = node.id == frame.hovered;
    final neighbor = frame.neighbors.containsKey(node.id);
    final color = node.orbit.color;
    final depthAtten = depth < 0 ? (.88 + depth / 920).clamp(.56, .88) : (.88 + depth / 1100).clamp(.88, 1.0);
    final opacity = depthAtten;
    final emphasized =
        selected || hovered || neighbor || frame.highlightMatches;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(radius);
    canvas.drawCircle(
      Offset.zero,
      2.7,
      fill
        ..shader = node.orbit.glow
        ..color = Colors.white.withValues(alpha: emphasized ? .88 : .43),
    );
    fill.shader = null;
    final tilt = node.id.isEven ? -.32 : .28;
    void rings(double start) {
      canvas.save();
      canvas.rotate(tilt);
      stroke.shader = SweepGradient(
        colors: [
          node.orbit.core,
          node.orbit.rim,
          color.withValues(alpha: .24),
          node.orbit.core,
        ],
      ).createShader(const Rect.fromLTRB(-1.6, -.52, 1.6, .52));
      for (final (width, weight, alpha) in const [
        (1.48, .19, .24),
        (1.54, .085, .48),
        (1.64, .035, .94),
      ]) {
        stroke
          ..color = Colors.white.withValues(alpha: alpha)
          ..strokeWidth = weight;
        canvas.drawArc(
          Rect.fromLTRB(-width, -width * .31, width, width * .31),
          start,
          math.pi,
          false,
          stroke,
        );
      }
      stroke.shader = null;
      for (var i = 0; i < 5; i++) {
        final a = .2 + i * 1.25;
        if ((a < math.pi) == (start == 0)) {
          canvas.drawCircle(
            Offset(1.57 * math.cos(a), .48 * math.sin(a)),
            .044,
            fill..color = node.orbit.rim,
          );
        }
      }
      canvas.restore();
    }

    if (node.pinned) rings(math.pi);
    const disc = Rect.fromLTWH(-1, -1, 2, 2);
    if (node.pending || surface == null || radius < 7) {
      canvas.drawCircle(
        Offset.zero,
        1,
        fill
          ..shader = node.orbit.globe
          ..color = Colors.white.withValues(
            alpha: node.pending ? .29 : opacity,
          ),
      );
      fill.shader = null;
      canvas.drawArc(
        disc.deflate(.13),
        3.7,
        .96,
        false,
        stroke
          ..strokeWidth = .8 / radius
          ..color = node.orbit.rim.withValues(alpha: .68),
      );
      if (node.pending) _glint(canvas, Offset.zero, .47, node.orbit.rim);
    } else {
      final dir = (frame.origin - center).direction;
      final period = 54 + node.id % 7 * 7;
      final shader = surface!;
      shader
        ..setFloat(0, _turn * (frame.seconds % period) / period)
        ..setFloat(1, node._phase)
        ..setFloat(2, opacity)
        ..setFloat(3, emphasized ? 1 : 0)
        ..setFloat(4, math.cos(dir))
        ..setFloat(5, math.sin(dir));
      var index = 6;
      for (final tint in [node.orbit.core, node.orbit.deep, node.orbit.rim]) {
        shader
          ..setFloat(index++, tint.r)
          ..setFloat(index++, tint.g)
          ..setFloat(index++, tint.b);
      }
      canvas.drawRect(
        disc,
        fill
          ..shader = shader
          ..color = Colors.white,
      );
      fill.shader = null;
    }
    if (node.pinned) rings(0);
    canvas.restore();
    if (node.pending) {
      stroke
        ..color = color.withValues(alpha: .72)
        ..strokeWidth = .9;
      final ring = Rect.fromCircle(center: center, radius: radius);
      for (var i = 0; i < 18; i++) {
        canvas.drawArc(ring, i * _turn / 18, .17, false, stroke);
      }
    }
    if (node.shared != null) {
      final moon = center + Offset.fromDirection(-.78, radius + 6);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius + 6),
        -1.42,
        1.18,
        false,
        stroke
          ..color = app.lavender.withValues(alpha: .65)
          ..strokeWidth = .8,
      );
      canvas.drawCircle(moon, 4.6, fill..color = const Color(0x4ac7bfff));
      canvas.drawCircle(moon, 2.4, fill..color = app.lavender);
    }
    if (selected || hovered) {
      final ring = Rect.fromCircle(center: center, radius: radius + 5);
      stroke
        ..color = app.ink
        ..strokeWidth = 1.25;
      for (var i = 0; i < 4; i++) {
        final angle = i * _turn / 4;
        canvas.drawArc(ring, angle - .28, .56, false, stroke);
        canvas.drawLine(
          center + Offset.fromDirection(angle, radius + 5),
          center + Offset.fromDirection(angle, radius + 8),
          stroke,
        );
      }
    } else if (emphasized) {
      canvas.drawCircle(
        center,
        radius + 3,
        stroke
          ..color = color.withValues(alpha: .7)
          ..strokeWidth = .9,
      );
    }
    if (pulseIds.contains(node.id)) {
      final t = reducedMotion ? .38 : (pulse?.value ?? 0.0);
      if (t > 0 && t < 1) {
        final eased = Curves.easeOutCubic.transform(t);
        final fade = reducedMotion ? .55 : (1 - t);
        final ripple = radius * (1.18 + 1.55 * eased);
        canvas.drawCircle(
          center,
          ripple,
          stroke
            ..color = Color.lerp(color, app.ink, .35)!.withValues(
              alpha: (.82 * fade).clamp(0.0, 1.0),
            )
            ..strokeWidth = reducedMotion ? 1.5 : (2.2 * (1 - .55 * eased)),
        );
        canvas.drawCircle(
          center,
          radius + 3.5,
          stroke
            ..color = app.warmGold.withValues(
              alpha: (.52 * fade).clamp(0.0, 1.0),
            )
            ..strokeWidth = 1.0,
        );
      }
    }
  }
}
