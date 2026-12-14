import 'dart:math' as math;
import 'dart:ui' show lerpDouble;
import 'dart:ui' as ui show Image, FragmentProgram, FragmentShader;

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
  _Orbit(this.index, this.radius, this.color, this.inclination, this.angle) {
    ring = List.generate(145, (step) => at(step * _turn / 144));
    anchor = at(const [2.67, .30, 2.92, .63, 3.80][index]);
  }

  final int index;
  final double radius, inclination, angle;
  final Color color;
  late final globe = RadialGradient(
    center: const Alignment(-.46, -.55),
    radius: .9,
    colors: [
      Color.lerp(color, Colors.white, .74)!,
      color,
      Color.lerp(color, const Color(0xff171b35), .68)!,
    ],
    stops: const [0, .39, 1],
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
  _Orbit(0, 98, Color(0xff8adbc9), .81, -.29),
  _Orbit(1, 142, Color(0xffe6c094), .98, .16),
  _Orbit(2, 185, Color(0xff9ec8fc), .67, -.15),
  _Orbit(3, 228, Color(0xfff0a8c9), .91, .25),
  _Orbit(4, 269, app.lavender, .69, -.08),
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

  static Offset originFor(Size size) => size.center(
    verticalControlsFor(size) ? const Offset(-19, 0) : Offset.zero,
  );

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

  @override
  State<MemoryGraph> createState() => _MemoryGraphState();
}

class _MemoryGraphState extends State<MemoryGraph>
    with SingleTickerProviderStateMixin {
  late final _transition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_animate);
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
    if (clock == _clock) return;
    _clock?.removeListener(_advance);
    _clock = clock;
    _lastTick = clock?.value ?? 0;
    clock?.addListener(_advance);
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
  final _textures = const AssetImage('assets/planets.png')
      .resolve(ImageConfiguration.empty);
  ImageInfo? _atlas;
  ui.FragmentShader? _surface;
  late final _listener = ImageStreamListener((image, synchronous) {
    _atlas?.dispose();
    _surface?.setImageSampler(
      0,
      image.image,
      filterQuality: FilterQuality.medium,
    );
    setState(() => _atlas = image);
  });

  @override
  void initState() {
    super.initState();
    _textures.addListener(_listener);
    _loadScene();
    _loadSurface();
  }

  Future<void> _loadSurface() async {
    try {
      final program = await ui.FragmentProgram.fromAsset('shaders/planet.frag');
      if (!mounted) return;
      final shader = program.fragmentShader();
      if (_atlas case final info?) {
        shader.setImageSampler(
          0,
          info.image,
          filterQuality: FilterQuality.medium,
        );
      }
      setState(() => _surface = shader);
    } catch (error) {
      // The original atlas remains usable on devices without runtime shaders.
      debugPrint('使用静态星球贴图：$error');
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
    _textures.removeListener(_listener);
    _surface?.dispose();
    _atlas?.dispose();
    if (_batch != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_batch!);
    }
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
                              child: CustomPaint(
                                painter: _OrbitPainter(frame, _atlas?.image),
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
                                  _atlas?.image,
                                  _surface,
                                  _clock != null,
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
                child: IconButton(
                  tooltip: widget.immersive ? '退出沉浸视图' : '展开记忆宇宙',
                  onPressed: widget.onToggleView,
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0xa6101a30),
                  ),
                  icon: Icon(
                    widget.immersive
                        ? LucideIcons.minimize
                        : LucideIcons.maximize,
                    color: app.ink,
                  ),
                ),
              ),
            Positioned(
              bottom: 10,
              right: 12,
              child: Material(
                color: app.surface.withValues(alpha: .93),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: app.border),
                ),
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
      child: DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xfffff9e3), Color(0xffffdb98), Color(0xffd78757)],
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x55ffb972),
              blurRadius: 22,
              spreadRadius: 3,
            ),
            BoxShadow(color: Color(0x88ffc77a), blurRadius: 8, spreadRadius: 1),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(1.2),
          child: IconButton(
            tooltip: '回到全景',
            onPressed: _overview,
            style: IconButton.styleFrom(
              foregroundColor: app.ink,
              backgroundColor: const Color(0xff151e3c),
              shape: const CircleBorder(),
              padding: const EdgeInsets.all(4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: ClipOval(
              child: SizedBox.square(
                dimension: diameter - 11,
                child:
                    widget.avatar ??
                    Icon(
                      LucideIcons.smile,
                      size: diameter * .45,
                      color: app.accent,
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
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xe910192e),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0x456479ae)),
            ),
            child: Padding(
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
            backgroundColor: app.canvas,
            textStyle: Theme.of(context).textTheme.labelSmall
                ?.copyWith(fontSize: 11, fontWeight: FontWeight.w600),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            side: BorderSide(color: orbit.color.withValues(alpha: .68)),
          ),
          child: Text('${orbit.title}  ${_scene.counts[orbit.index]}'),
        ),
      ),
    );
  }
}

class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.frame, this.atlas);
  final ui.Image? atlas;
  final _Frame frame;

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.atlas != atlas ||
      old.frame.view != frame.view ||
      old.frame.size != frame.size ||
      old.frame.scene != frame.scene ||
      !mapEquals(old.frame.clusters, frame.clusters);

  @override
  void paint(Canvas canvas, Size size) {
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
        ..color = orbit.color.withValues(alpha: occupied ? .33 : .08)
        ..strokeWidth = .75;
      canvas.drawPath(rear, stroke);
      stroke
        ..color = orbit.color.withValues(alpha: occupied ? .62 : .13)
        ..strokeWidth = .95;
      canvas.drawPath(front, stroke);
      if (frame.clusters[orbit.index] case final cluster?) {
        final anchor = frame.screen(orbit.anchor);
        if (!cluster.contains(anchor)) {
          canvas.drawLine(anchor, cluster.center, stroke);
        }
      }
    }
    _sunlight(canvas);
  }

  static final _corona = const RadialGradient(
    colors: [
      Color(0xaaffd395),
      Color(0x76ffc99e),
      Color(0x27db92d6),
      Color(0x006866e1),
    ],
    stops: [0, .20, .52, 1],
  ).createShader(const Rect.fromLTWH(-1, -1, 2, 2));

  void _sunlight(Canvas canvas) {
    final radius = frame.avatarDiameter * .537;
    canvas.save();
    canvas.translate(frame.origin.dx, frame.origin.dy);
    canvas.scale(radius * 4.2);
    canvas.drawCircle(Offset.zero, 1, Paint()..shader = _corona);
    canvas.restore();
    if (atlas case final image?) {
      canvas.drawImageRect(
        image,
        const Rect.fromLTWH(1040, 528, 451, 451),
        Rect.fromCircle(center: frame.origin, radius: radius),
        Paint()
          ..blendMode = BlendMode.screen
          ..filterQuality = FilterQuality.medium,
      );
    }
  }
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
          alpha: emphasized ? .89 : (active == null ? .18 : .08),
        )
        ..strokeWidth = emphasized ? 1.65 : .7;
      canvas.drawPath(path, stroke);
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
      canvas.drawRRect(surface, Paint()..color = const Color(0xcc0c1527));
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
  // Source rectangles correspond to the five orbiting planets in the 1536 × 1024 atlas.
  static const _discs = [
    Rect.fromLTWH(32, 29, 442, 442),
    Rect.fromLTWH(541, 27, 446, 446),
    Rect.fromLTWH(1053, 27, 445, 445),
    Rect.fromLTWH(31, 531, 441, 447),
    Rect.fromLTWH(533, 530, 447, 447),
  ];

  const _Planets(this.frame, this.atlas, this.surface, this.animate);
  final _Frame frame;
  final ui.Image? atlas;
  final ui.FragmentShader? surface;
  final bool animate;

  @override
  bool shouldRepaint(_Planets old) =>
      old.frame != frame ||
      old.surface != surface ||
      old.atlas != atlas ||
      old.animate != animate;

  @override
  void paint(Canvas canvas, Size size) {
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
    final opacity = (.88 + depth / 1000).clamp(.62, 1.0);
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
      for (final (width, weight, alpha) in const [
        (1.42, .16, .60),
        (1.57, .045, .92),
        (1.69, .065, .60),
      ]) {
        stroke
          ..color = Color.lerp(color, app.ink, .52)!.withValues(alpha: alpha)
          ..strokeWidth = weight;
        canvas.drawArc(
          Rect.fromLTRB(-width, -width * .31, width, width * .31),
          start,
          math.pi,
          false,
          stroke,
        );
      }
      canvas.restore();
    }

    if (node.pinned) rings(math.pi);
    const disc = Rect.fromLTWH(-1, -1, 2, 2);
    final image = atlas;
    if (node.pending || image == null) {
      canvas.drawCircle(
        Offset.zero,
        1,
        fill
          ..shader = node.orbit.globe
          ..color = Colors.white.withValues(
            alpha: node.pending ? .32 : opacity,
          ),
      );
    } else {
      canvas.save();
      // Turn the lit hemisphere toward this partner's central star.
      canvas.rotate((frame.origin - center).direction + math.pi * .75);
      canvas.clipPath(Path()..addOval(disc));
      final source = _discs[node.orbit.index];
      final shader = surface;
      if (shader != null && animate && radius >= 7) {
        final seconds = frame.seconds;
        final period = 54 + node.id % 7 * 7;
        shader
          ..setFloat(0, source.center.dx / image.width)
          ..setFloat(1, source.center.dy / image.height)
          ..setFloat(2, source.width * .46 / image.width)
          ..setFloat(3, source.height * .46 / image.height)
          ..setFloat(4, _turn * (seconds % period) / period)
          ..setFloat(5, opacity);
        canvas.drawRect(
          disc,
          fill
            ..shader = shader
            ..color = Colors.white,
        );
        fill.shader = null;
      } else {
        canvas.drawImageRect(
          image,
          source,
          disc,
          fill
            ..filterQuality = FilterQuality.medium
            ..color = Colors.white.withValues(alpha: opacity),
        );
      }
      canvas.restore();
      stroke
        ..strokeWidth = .75 / radius
        ..color = color.withValues(alpha: .5);
      canvas.drawCircle(Offset.zero, 1, stroke);
    }
    if (node.pinned) rings(0);
    canvas.restore();
    fill.shader = null;
    if (node.pending) {
      stroke
        ..color = color
        ..strokeWidth = 1.6;
      final ring = Rect.fromCircle(center: center, radius: radius);
      for (var segment = 0; segment < 10; segment++) {
        canvas.drawArc(ring, segment * _turn / 10, .35, false, stroke);
      }
    }
    if (node.shared != null) {
      final source = center + Offset(radius + 3, -radius - 1);
      stroke
        ..color = app.lavender
        ..strokeWidth = 1.1;
      canvas.drawCircle(source, 2.25, stroke);
      canvas.drawCircle(source + const Offset(3, -1.5), 2.25, stroke);
    }
    if (emphasized) {
      stroke
        ..color = selected || hovered ? app.ink : color
        ..strokeWidth = selected ? 1.7 : 1;
      canvas.drawCircle(center, radius + (selected ? 4 : 3), stroke);
    }
  }
}
