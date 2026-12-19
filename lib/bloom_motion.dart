import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'sky_motion.dart';
import 'theme.dart';

/// Playful spring-tactile hover, lift-bounce & jelly press wrapper inspired by
/// the Douyin desktop agent video & Apple Bloom micro-interactions.
/// Zero infinite tickers (`pumpAndSettle`-safe).
class BloomTapScale extends StatefulWidget {
  const BloomTapScale({
    super.key,
    required this.child,
    this.onTap,
    this.hoverScale = 1.022,
    this.pressScale = 0.945,
    this.hoverLiftY = -2.0,
    this.borderRadius = 16,
    this.spotlight = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double hoverScale;
  final double pressScale;
  final double hoverLiftY;
  final double borderRadius;
  final bool spotlight;

  @override
  State<BloomTapScale> createState() => _BloomTapScaleState();
}

class _BloomTapScaleState extends State<BloomTapScale> {
  bool _hovered = false;
  bool _pressed = false;
  Offset? _localPos;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final pal = CompanionPalette.of(context);
    final scale = still
        ? 1.0
        : _pressed
        ? widget.pressScale
        : _hovered
        ? widget.hoverScale
        : 1.0;
    final offsetY = still
        ? 0.0
        : _pressed
        ? 1.0
        : _hovered
        ? widget.hoverLiftY
        : 0.0;

    Widget content = widget.child;
    if (widget.spotlight && !still) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            content,
            if (_hovered && _localPos != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _CursorBloomPainter(
                      center: _localPos!,
                      color: pal.spotlightGlow,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onHover: widget.spotlight && !still
          ? (e) => setState(() => _localPos = e.localPosition)
          : null,
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
        _localPos = null;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: widget.onTap != null
            ? (_) => setState(() => _pressed = true)
            : null,
        onTapUp: widget.onTap != null
            ? (_) => setState(() => _pressed = false)
            : null,
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: offsetY),
          duration: still
              ? Duration.zero
              : Duration(milliseconds: _pressed ? 85 : 260),
          curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
          builder: (_, dy, child) => Transform.translate(
            offset: Offset(0, dy),
            child: child,
          ),
          child: AnimatedScale(
            scale: scale,
            duration: still
                ? Duration.zero
                : Duration(milliseconds: _pressed ? 85 : 260),
            curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
            child: content,
          ),
        ),
      ),
    );
  }
}

/// Gentle organic floating bob driven by `SkyMotion.clockOf(context)` so
/// partner avatars feel softly alive like the video desktop companion, while
/// staying 100% static in reduced-motion mode and widget tests.
class BloomFloatBob extends StatelessWidget {
  const BloomFloatBob({
    super.key,
    required this.child,
    this.amplitude = 2.4,
    this.periodSeconds = 3.6,
  });

  final Widget child;
  final double amplitude;
  final double periodSeconds;

  @override
  Widget build(BuildContext context) {
    final clock = SkyMotion.clockOf(context);
    if (clock == null || MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return ValueListenableBuilder<double>(
      valueListenable: clock,
      child: child,
      builder: (_, sec, child) {
        final dy = math.sin(sec * 2 * math.pi / periodSeconds) * amplitude;
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
    );
  }
}

class _CursorBloomPainter extends CustomPainter {
  const _CursorBloomPainter({required this.center, required this.color});
  final Offset center;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.max(size.width, size.height) * 0.72;
    if (radius <= 0) return;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [color, color.withValues(alpha: 0)],
      ).createShader(rect);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(_CursorBloomPainter old) =>
      old.center != center || old.color != color;
}

/// Full-window adaptive backdrop:
/// - In Starfield mode (`星夜流光` or user override): preserves the user's
///   beloved `assets/starfall.png` + `SkyMotion` dynamic starfield.
/// - In Bloom Mesh mode (`晨光素白` / `暖雾拿铁` / `樱雾琉璃` / `暗曜极简`):
///   paints organic silk-petal Bloom luminous orbs driven gently by
///   `SkyMotion.clockOf(context)` (static in reduced-motion and tests).
class BloomAmbientBackdrop extends StatelessWidget {
  const BloomAmbientBackdrop({
    super.key,
    required this.showStarfield,
  });

  final bool showStarfield;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final clock = SkyMotion.clockOf(context);
    final still = MediaQuery.disableAnimationsOf(context);

    return AnimatedSwitcher(
      duration: motionDuration(context, const Duration(milliseconds: 360)),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: showStarfield
          ? Stack(
              key: const ValueKey('starfield-backdrop'),
              fit: StackFit.expand,
              children: [
                const Image(
                  image: starfall,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                ),
                const SkyBackdrop(),
                if (!pal.isDark)
                  // Subtle misty veil if user enables Starfall under a light palette
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: pal.canvas.withValues(alpha: 0.74),
                    ),
                  ),
              ],
            )
          : RepaintBoundary(
              key: ValueKey('bloom-backdrop-${pal.id.name}'),
              child: clock == null || still
                  ? CustomPaint(
                      painter: _BloomSilkPainter(palette: pal, seconds: 0),
                      child: const SizedBox.expand(),
                    )
                  : ValueListenableBuilder<double>(
                      valueListenable: clock,
                      builder: (_, sec, _) => CustomPaint(
                        painter: _BloomSilkPainter(palette: pal, seconds: sec),
                        child: const SizedBox.expand(),
                      ),
                    ),
            ),
    );
  }
}

class _BloomSilkPainter extends CustomPainter {
  const _BloomSilkPainter({required this.palette, required this.seconds});

  final CompanionPalette palette;
  final double seconds;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = palette.canvas);

    final phase = seconds * 0.22;
    final dx1 = math.sin(phase) * size.width * 0.04;
    final dy1 = math.cos(phase * 0.8) * size.height * 0.035;
    final dx2 = math.cos(phase * 0.7) * size.width * 0.045;
    final dy2 = math.sin(phase * 0.9) * size.height * 0.04;

    void orb(Offset center, double radius, Color color, double alpha) {
      final r = Rect.fromCircle(center: center, radius: radius);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: alpha * 0.36),
              color.withValues(alpha: 0),
            ],
            stops: const [0, 0.52, 1],
          ).createShader(r),
      );
    }

    final diag = math.sqrt(size.width * size.width + size.height * size.height);
    final strength = palette.isDark ? 0.55 : 0.92;

    // Top-left luminous petal fold
    orb(
      Offset(size.width * 0.18 + dx1, size.height * 0.16 + dy1),
      diag * 0.42,
      palette.ambientOrbA,
      0.85 * strength,
    );
    // Top-right secondary silk glow
    orb(
      Offset(size.width * 0.82 - dx2, size.height * 0.24 + dy2),
      diag * 0.38,
      palette.ambientOrbB,
      0.78 * strength,
    );
    // Bottom-right warm Bloom counterbalance
    orb(
      Offset(size.width * 0.72 + dx1 * 0.7, size.height * 0.86 - dy1),
      diag * 0.44,
      palette.ambientOrbC,
      0.82 * strength,
    );
  }

  @override
  bool shouldRepaint(_BloomSilkPainter old) =>
      old.palette != palette || (old.seconds - seconds).abs() > 0.04;
}

/// Sleek 5-orb quick system palette switcher + optional Starfield toggle.
/// Fits seamlessly in the floating sidebar footer or Welcome top capsule.
class BloomPaletteBar extends StatelessWidget {
  const BloomPaletteBar({
    super.key,
    required this.controller,
    this.compact = false,
  });

  final ThemeController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    if (compact) {
      final nextIndex =
          (CompanionPalette.all.indexWhere((p) => p.id == controller.paletteId) +
              1) %
          CompanionPalette.all.length;
      final next = CompanionPalette.all[nextIndex];
      return Tooltip(
        message: '切换主题色调（当前：${pal.label} → ${next.label}）',
        child: BloomTapScale(
          borderRadius: 12,
          onTap: () => controller.selectPalette(next.id),
          child: Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: pal.hoverFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: pal.whisperRim),
            ),
            child: _PaletteOrb(palette: pal, selected: true, size: 16),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: pal.hoverFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: pal.whisperRim),
      ),
      child: Row(
        children: [
          Icon(
            pal.isDark ? LucideIcons.moonStar : LucideIcons.sun,
            size: 14,
            color: pal.muted,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final item in CompanionPalette.all)
                  Tooltip(
                    message: '${item.label} · ${item.tagline}',
                    child: BloomTapScale(
                      borderRadius: 99,
                      hoverScale: 1.18,
                      pressScale: 0.9,
                      spotlight: false,
                      onTap: () => controller.selectPalette(item.id),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: _PaletteOrb(
                          palette: item,
                          selected: item.id == controller.paletteId,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: controller.showStarfield ? '关闭星空画布（切至 Bloom 光晕）' : '叠加动态星空画布',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => controller.setShowStarfield(!controller.showStarfield),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  LucideIcons.sparkles,
                  size: 14,
                  color: controller.showStarfield ? pal.accent : pal.subtle,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaletteOrb extends StatelessWidget {
  const _PaletteOrb({
    required this.palette,
    required this.selected,
    required this.size,
  });

  final CompanionPalette palette;
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final activePal = CompanionPalette.of(context);
    return AnimatedContainer(
      duration: motionDuration(context, const Duration(milliseconds: 200)),
      curve: Curves.easeOutCubic,
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [palette.swatchPrimary, palette.swatchSecondary],
        ),
        border: Border.all(
          color: selected ? activePal.accent : activePal.hairlineStrong,
          width: selected ? 2.1 : 1,
        ),
        boxShadow: selected
            ? [
                BoxShadow(
                  color: activePal.accent.withValues(alpha: 0.45),
                  blurRadius: 8,
                ),
              ]
            : null,
      ),
    );
  }
}

/// Editorial palette showcase grid for System Settings (`01 主题与外观` / header).
class BloomPaletteGrid extends StatelessWidget {
  const BloomPaletteGrid({super.key, required this.controller});

  final ThemeController controller;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final item in CompanionPalette.all)
          _PaletteCard(
            palette: item,
            selected: item.id == controller.paletteId,
            active: pal,
            onTap: () => controller.selectPalette(item.id),
          ),
      ],
    );
  }
}

class _PaletteCard extends StatelessWidget {
  const _PaletteCard({
    required this.palette,
    required this.selected,
    required this.active,
    required this.onTap,
  });

  final CompanionPalette palette;
  final bool selected;
  final CompanionPalette active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BloomTapScale(
    borderRadius: 14,
    onTap: onTap,
    child: AnimatedContainer(
      duration: motionDuration(context, const Duration(milliseconds: 200)),
      width: 148,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: selected ? active.selectedFill : active.cardGlass,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected ? active.accent : active.hairline,
          width: selected ? 1.4 : 1,
        ),
      ),
      child: Row(
        children: [
          _PaletteOrb(palette: palette, selected: selected, size: 22),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  palette.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active.ink,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  palette.isDark ? '深色' : '浅色',
                  style: TextStyle(color: active.muted, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
