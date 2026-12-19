import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// One clock shared by the visible sky and orbital scene.
class SkyMotion extends StatefulWidget {
  const SkyMotion({super.key, required this.child});
  final Widget child;

  static ValueListenable<double>? clockOf(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false) {
      return null;
    }
    return context.findAncestorStateOfType<_SkyMotionState>()?._seconds;
  }

  @override
  State<SkyMotion> createState() => _SkyMotionState();
}

class _SkyMotionState extends State<SkyMotion> with WidgetsBindingObserver {
  final _seconds = ValueNotifier(0.0);
  Timer? _timer;
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    _sync(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync(state);

  void _sync(AppLifecycleState? state) {
    if (_enabled &&
        (state == null ||
            state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive)) {
      final start = _seconds.value;
      _timer ??= Timer.periodic(const Duration(milliseconds: 16), (timer) {
        _seconds.value = start + timer.tick * .016;
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SkyDrift extends StatelessWidget {
  const SkyDrift({super.key, required this.child, required this.chat});
  final Widget child;
  final bool chat;

  @override
  Widget build(BuildContext context) {
    final clock = SkyMotion.clockOf(context);
    if (clock == null) return child;
    return ValueListenableBuilder<double>(
      valueListenable: clock,
      child: child,
      builder: (_, seconds, backdrop) {
        final amplitude = chat ? 4.0 : 13.0;
        return Transform.translate(
          offset: Offset(
            amplitude * math.sin(seconds * .15),
            amplitude * .48 * math.sin(seconds * .21),
          ),
          child: backdrop,
        );
      },
    );
  }
}

class SkyLights extends StatelessWidget {
  const SkyLights({
    super.key,
    this.dim = false,
    this.galaxy = false,
    this.alignment = Alignment.center,
  });
  final Alignment alignment;
  final bool dim;
  final bool galaxy;

  @override
  Widget build(BuildContext context) {
    final clock = SkyMotion.clockOf(context);
    if (clock == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _Lights(clock, dim, galaxy, alignment),
          willChange: true,
        ),
      ),
    );
  }
}

class _Lights extends CustomPainter {
  _Lights(this.clock, this.dim, this.galaxy, this.alignment)
    : super(repaint: clock);
  final Alignment alignment;
  final ValueListenable<double> clock;
  final bool dim, galaxy;
  static final _stars = _starField();

  static List<({Offset p, double size, double phase, double speed})>
  _starField() {
    final random = math.Random(113);
    return List.generate(112, (_) {
      final x = random.nextDouble();
      return (
        p: Offset(x, random.nextDouble() * (.64 - .30 * x)),
        size: .45 + random.nextDouble() * .8,
        phase: random.nextDouble() * 2 * math.pi,
        speed: 1.0 + random.nextDouble() * 1.5,
      );
    });
  }

  void _galaxy(Canvas canvas, Size size, double seconds, double strength) {
    final glow = Paint()..blendMode = BlendMode.screen;
    for (final (x, y, phase, tint) in const [
      (.42, .17, .0, Color(0xff5066ff)),
      (.65, .34, 2.1, Color(0xff36bcff)),
      (.84, .58, 4.2, Color(0xffff925e)),
    ]) {
      final wave = math.sin(seconds * .52 - phase);
      canvas.save();
      canvas.translate(
        size.width * (x + .046 * math.sin(seconds * .21 + phase)),
        size.height * (y + .027 * wave),
      );
      canvas.rotate(y > .5 ? -.24 : .44);
      canvas.scale(size.width * .225, size.height * .145);
      const bounds = Rect.fromLTWH(-1, -1, 2, 2);
      glow.shader = RadialGradient(
        colors: [
          tint.withValues(alpha: strength * (.22 + .16 * wave)),
          tint.withValues(alpha: 0),
        ],
      ).createShader(bounds);
      canvas.drawOval(bounds, glow);
      canvas.restore();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final time = clock.value;
    final strength = dim ? .83 : 1.0;
    if (galaxy) _galaxy(canvas, size, time, strength);
    // Match the cover crop of starfall.png, including on window resize.
    const source = Size(1672, 941);
    final scale = math.max(
      size.width / source.width,
      size.height / source.height,
    );
    final sky = alignment.inscribe(source * scale, Offset.zero & size);
    final paint = Paint();
    final bounds = (Offset.zero & size).inflate(8);
    for (final star in _stars) {
      final p =
          sky.topLeft + Offset(star.p.dx * sky.width, star.p.dy * sky.height);
      if (!bounds.contains(p)) continue;
      final pulse = .5 + .5 * math.sin(time * star.speed + star.phase);
      final light = strength * (.13 + .84 * pulse * pulse);
      paint.color = const Color(0xff70cfff).withValues(alpha: light * .11);
      canvas.drawCircle(p, star.size * 2.1, paint);
      paint.color = const Color(0xffe6f8ff).withValues(alpha: light);
      canvas.drawCircle(p, star.size * (.63 + pulse * .37), paint);
      if (star.size > 1.12 && pulse > .68) {
        final reach = (pulse - .68) * 20;
        paint
          ..strokeWidth = .65
          ..color = const Color(0xffd5efff).withValues(alpha: light * .65);
        canvas.drawLine(p - Offset(0, reach), p + Offset(0, reach), paint);
        canvas.drawLine(p - Offset(reach, 0), p + Offset(reach, 0), paint);
      }
    }

    // Alternate quiet intervals and trajectories, with at most one meteor.
    final cycle = time % 60;
    for (final (start, x, y, length) in const [
      (4.0, .84, .06, .25),
      (21.5, .47, .04, .20),
      (35.0, .97, .15, .16),
      (51.0, .62, .09, .29),
    ]) {
      final t = (cycle - start) / 1.9;
      if (t <= 0 || t >= 1) continue;
      final intensity = math.sin(math.pi * t) * strength;
      final run = math.min(size.width * length * 1.25, size.height * 1.24);
      final path = Offset(-run, math.min(run * .54, size.height * .42));
      final head =
          Offset(size.width * x, size.height * (y + (dim ? .13 : .04))) +
          path * t;
      final tail = head - path * math.min(t, .64 * math.sin(math.pi * t));
      paint
        ..color = const Color(0x46ffffff)
        ..strokeWidth = 5.5
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [
            const Color(0x003597ff),
            const Color(0xff6edcff).withValues(alpha: .94 * intensity),
            Colors.white.withValues(alpha: intensity),
          ],
          stops: const [0, .83, 1],
        ).createShader(Rect.fromPoints(head, tail));
      canvas.drawLine(tail, head, paint);
      paint
        ..color = Colors.white
        ..strokeWidth = 1.65;
      canvas.drawLine(tail, head, paint);
      final halo = Rect.fromCircle(center: head, radius: 16);
      paint.shader = RadialGradient(
        colors: [
          const Color(0xffffe8d0).withValues(alpha: intensity * .92),
          const Color(0xff70deff).withValues(alpha: intensity * .29),
          const Color(0x003597ff),
        ],
        stops: const [0, .28, 1],
      ).createShader(halo);
      canvas.drawOval(halo, paint);
      paint.shader = null;
      paint.color = const Color(0xffffebcc).withValues(alpha: intensity);
      canvas.drawCircle(head, 2.6 * intensity, paint);
      for (var i = 1; i <= 8; i++) {
        final lag = (i + .35 * math.sin(time * 5 + i)) / 11;
        final spark =
            Offset.lerp(head, tail, lag)! +
            Offset(0, math.sin(i * 42.0) * lag * 8);
        paint.color = const Color(0xffc7efff)
            .withValues(alpha: intensity * (1 - lag));
        canvas.drawCircle(spark, .95, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Lights old) =>
      old.dim != dim ||
      old.clock != clock ||
      old.galaxy != galaxy ||
      old.alignment != alignment;
}
