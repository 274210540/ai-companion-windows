import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'bloom_motion.dart';
import 'forms.dart';
import 'sky_motion.dart';
import 'theme.dart';

class WallpaperPreset {
  const WallpaperPreset({
    required this.id,
    required this.label,
    required this.asset,
    required this.tag,
    this.animatedAsset,
  });

  final String id;
  final String label;
  final String asset;
  final String tag;
  final String? animatedAsset;
  bool get isAnimated => animatedAsset != null;
}

const bundledWallpapers = <WallpaperPreset>[
  WallpaperPreset(
    id: 'starfall',
    label: '流星星海',
    asset: 'assets/starfall.png',
    tag: '经典星空',
  ),
  WallpaperPreset(
    id: 'dragon',
    label: '龙族 · 绘梨衣',
    asset: 'assets/wallpapers/dragon-raja-erii.jpg',
    animatedAsset: 'assets/wallpapers/dragon-raja-erii.webp',
    tag: '动态壁纸',
  ),
  WallpaperPreset(
    id: 'elaina',
    label: '窗畔白丝少女',
    asset: 'assets/wallpapers/elaina-window.jpg',
    animatedAsset: 'assets/wallpapers/elaina-window.webp',
    tag: '动态壁纸',
  ),
  WallpaperPreset(
    id: 'minecraft',
    label: 'Minecraft 壁炉',
    asset: 'assets/wallpapers/minecraft-fireplace.jpg',
    animatedAsset: 'assets/wallpapers/minecraft-fireplace.webp',
    tag: '动态壁纸',
  ),
  WallpaperPreset(
    id: 'ayaka_live',
    label: '神里绫华 · 光影',
    asset: 'assets/wallpapers/genshin-ayaka.jpg',
    animatedAsset: 'assets/wallpapers/genshin-ayaka.webp',
    tag: '动态壁纸',
  ),
  WallpaperPreset(
    id: 'snow',
    label: '行雪落花',
    asset: 'assets/wallpapers/snow-petals.jpg',
    tag: '国风诗意',
  ),
  WallpaperPreset(
    id: 'yoimiya',
    label: '宵宫与绫华',
    asset: 'assets/wallpapers/yoimiya-ayaka.jpg',
    tag: '樱风微光',
  ),
  WallpaperPreset(
    id: 'fgo',
    label: 'FGO 光之环',
    asset: 'assets/wallpapers/fgo-ring-of-light.jpg',
    tag: '穹顶圣光',
  ),
  WallpaperPreset(
    id: 'sunset',
    label: '静谧落日',
    asset: 'assets/wallpapers/quiet-sunset.jpg',
    tag: '暖调暮色',
  ),
  WallpaperPreset(
    id: 'moshang',
    label: '陌上云',
    asset: 'assets/wallpapers/moshangyun.jpg',
    tag: '清朗云空',
  ),
  WallpaperPreset(
    id: 'clouds',
    label: '落日云海',
    asset: 'assets/wallpapers/sunset-clouds.jpg',
    tag: '金色晚霞',
  ),
];

const ambientFxCatalog = <({String id, String label, IconData icon})>[
  (id: 'meteors', label: '流星雨', icon: LucideIcons.sparkles),
  (id: 'sparkles', label: '星光闪闪', icon: LucideIcons.star),
  (id: 'sakura', label: '落樱花瓣', icon: LucideIcons.flower2),
  (id: 'snow', label: '轻雪飘落', icon: LucideIcons.snowflake),
  (id: 'fireflies', label: '暖光萤火', icon: LucideIcons.flame),
  (id: 'rain', label: '细雨微光', icon: LucideIcons.cloudRain),
];

ImageProvider resolveWallpaperProvider(
  ThemeController? controller, {
  bool animated = false,
}) {
  if (controller == null) return starfall;
  if (controller.wallpaperId == 'custom') {
    final path = controller.customWallpaperPath;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      if (file.existsSync()) return FileImage(file);
    }
  }
  for (final wp in bundledWallpapers) {
    if (wp.id == controller.wallpaperId) {
      if (animated && wp.animatedAsset != null) {
        return AssetImage(wp.animatedAsset!);
      }
      return AssetImage(wp.asset);
    }
  }
  return starfall;
}

/// 6-layer built-in ambient FX overlay driven strictly by [SkyMotion.clockOf]
/// so widget tests and reduced-motion modes stay 100% deterministic.
class AmbientFxLayer extends StatelessWidget {
  const AmbientFxLayer({
    super.key,
    required this.enabledFx,
    this.intensity = 1.0,
  });

  final Set<String> enabledFx;
  final double intensity;

  @override
  Widget build(BuildContext context) {
    if (enabledFx.isEmpty) return const SizedBox.shrink();
    final pal = CompanionPalette.of(context);
    final clock = SkyMotion.clockOf(context);
    final still = MediaQuery.disableAnimationsOf(context);
    if (clock == null || still) {
      return IgnorePointer(
        child: CustomPaint(
          painter: _AmbientFxPainter(
            seconds: 4.2,
            enabledFx: enabledFx,
            intensity: intensity,
            accent: pal.accent,
            isDark: pal.isDark,
          ),
        ),
      );
    }
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: clock,
          builder: (_, _) => CustomPaint(
            painter: _AmbientFxPainter(
              seconds: clock.value,
              enabledFx: enabledFx,
              intensity: intensity,
              accent: pal.accent,
              isDark: pal.isDark,
            ),
          ),
        ),
      ),
    );
  }
}

class _AmbientFxPainter extends CustomPainter {
  const _AmbientFxPainter({
    required this.seconds,
    required this.enabledFx,
    required this.intensity,
    required this.accent,
    required this.isDark,
  });

  final double seconds;
  final Set<String> enabledFx;
  final double intensity;
  final Color accent;
  final bool isDark;

  double _hash(int seed) {
    final x = math.sin(seed * 12.9898 + 78.233) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = seconds;
    final scale = intensity.clamp(0.3, 1.8);

    // 1. ✨ 星光闪闪 (4-point diamond starlight)
    if (enabledFx.contains('sparkles')) {
      final count = (36 * scale).round().clamp(12, 64);
      final paint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < count; i++) {
        final x = _hash(i * 7 + 1) * size.width;
        final y = _hash(i * 7 + 2) * size.height * 0.85;
        final phase = _hash(i * 7 + 3) * math.pi * 2;
        final speed = 1.1 + _hash(i * 7 + 4) * 1.8;
        final pulse = 0.5 + 0.5 * math.sin(t * speed + phase);
        final alpha = (pulse * pulse * (isDark ? 0.82 : 0.65)).clamp(0.0, 1.0);
        if (alpha < 0.08) continue;
        final r = (2.2 + _hash(i * 7 + 5) * 3.8) * (0.65 + 0.45 * pulse);
        paint.color = accent.withValues(alpha: alpha);
        final path = Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r, y)
          ..quadraticBezierTo(x, y, x, y - r)
          ..close();
        canvas.drawPath(path, paint);
      }
    }

    // 2. 🌠 流星雨 (diagonal shooting stars)
    if (enabledFx.contains('meteors')) {
      final slots = (3 * scale).round().clamp(1, 5);
      for (var i = 0; i < slots; i++) {
        final cycle = 4.6 + i * 1.9;
        final local = ((t + i * 1.7) % cycle) / 1.15;
        if (local < 0 || local > 1) continue;
        final sx = size.width * (0.28 + _hash(i * 19 + 5) * 0.65);
        final sy = size.height * (0.04 + _hash(i * 19 + 9) * 0.28);
        final dx = -size.width * 0.22 * local;
        final dy = size.height * 0.16 * local;
        final hx = sx + dx;
        final hy = sy + dy;
        final tx = hx + 74;
        final ty = hy - 34;
        final alpha = math.sin(local * math.pi) * (isDark ? 0.85 : 0.68);
        final p = Paint()
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            colors: [
              Colors.white.withValues(alpha: alpha),
              accent.withValues(alpha: alpha * 0.55),
              accent.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromPoints(Offset(hx, hy), Offset(tx, ty)));
        canvas.drawLine(Offset(hx, hy), Offset(tx, ty), p);
      }
    }

    // 3. 🌸 落樱花瓣
    if (enabledFx.contains('sakura')) {
      final count = (24 * scale).round().clamp(10, 44);
      final paint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < count; i++) {
        final baseX = _hash(i * 11 + 2) * size.width;
        final baseY = _hash(i * 11 + 3) * size.height;
        final speedY = 26 + _hash(i * 11 + 4) * 32;
        final speedX = -18 - _hash(i * 11 + 5) * 20;
        final x =
            (baseX + t * speedX + math.sin(t * 1.3 + i) * 16) %
            (size.width + 40);
        final y = (baseY + t * speedY) % (size.height + 40) - 20;
        final rot = t * (0.9 + _hash(i * 11 + 6)) + i;
        final r = 4.6 + _hash(i * 11 + 7) * 4.4;
        canvas.save();
        canvas.translate(x < -20 ? x + size.width + 40 : x, y);
        canvas.rotate(rot);
        paint.color = const Color(0xFFFFC5DF).withValues(
          alpha: isDark ? 0.72 : 0.78,
        );
        canvas.drawOval(
          Rect.fromCenter(center: Offset.zero, width: r * 1.8, height: r),
          paint,
        );
        canvas.restore();
      }
    }

    // 4. ❄️ 轻雪飘落
    if (enabledFx.contains('snow')) {
      final count = (38 * scale).round().clamp(14, 68);
      final paint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < count; i++) {
        final baseX = _hash(i * 13 + 1) * size.width;
        final baseY = _hash(i * 13 + 2) * size.height;
        final vy = 22 + _hash(i * 13 + 3) * 36;
        final x =
            (baseX + math.sin(t * 0.9 + i) * 22 + size.width) % size.width;
        final y = (baseY + t * vy) % (size.height + 24) - 12;
        final r = 1.6 + _hash(i * 13 + 4) * 3.0;
        paint.color = Colors.white.withValues(alpha: isDark ? 0.72 : 0.85);
        canvas.drawCircle(Offset(x, y), r, paint);
      }
    }

    // 5. 🔥 暖光萤火
    if (enabledFx.contains('fireflies')) {
      final count = (22 * scale).round().clamp(8, 40);
      for (var i = 0; i < count; i++) {
        final baseX = _hash(i * 17 + 1) * size.width;
        final baseY = _hash(i * 17 + 2) * size.height;
        final vy = 12 + _hash(i * 17 + 3) * 18;
        final x =
            (baseX + math.sin(t * 1.1 + i * 1.7) * 28 + size.width) %
            size.width;
        final y = (baseY - t * vy) % (size.height + 30);
        final ry = y < -15 ? y + size.height + 30 : y;
        final glow = 0.35 + 0.65 * (0.5 + 0.5 * math.sin(t * 2.4 + i));
        final r = 2.6 + _hash(i * 17 + 4) * 3.2;
        final paint = Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFFFFE59D).withValues(alpha: glow * 0.9),
              const Color(0xFFFFA84D).withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: Offset(x, ry), radius: r * 3.2));
        canvas.drawCircle(Offset(x, ry), r * 3.2, paint);
      }
    }

    // 6. 🌧️ 细雨微光
    if (enabledFx.contains('rain')) {
      final count = (52 * scale).round().clamp(18, 90);
      final paint = Paint()
        ..color = accent.withValues(alpha: isDark ? 0.28 : 0.24)
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round;
      for (var i = 0; i < count; i++) {
        final baseX = _hash(i * 23 + 1) * (size.width + 160);
        final baseY = _hash(i * 23 + 2) * size.height;
        final vy = 320 + _hash(i * 23 + 3) * 220;
        final y = (baseY + t * vy) % (size.height + 40) - 20;
        final x = (baseX - (y / size.height) * 70) % (size.width + 80);
        final len = 14 + _hash(i * 23 + 4) * 14;
        canvas.drawLine(Offset(x, y), Offset(x - len * 0.16, y + len), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_AmbientFxPainter old) =>
      old.seconds != seconds ||
      old.intensity != intensity ||
      old.accent != accent ||
      old.isDark != isDark ||
      old.enabledFx != enabledFx;
}

/// Interactive Wallpaper & Built-In Ambient FX Picker Dialog.
Future<void> showWallpaperFxDialog(
  BuildContext context,
  ThemeController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _WallpaperFxDialog(controller: controller),
);

class _WallpaperFxDialog extends StatelessWidget {
  const _WallpaperFxDialog({required this.controller});
  final ThemeController controller;

  Future<void> _importLocal(BuildContext context) async {
    try {
      const group = XTypeGroup(
        label: '壁纸图片',
        extensions: ['png', 'jpg', 'jpeg', 'webp'],
      );
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file != null) {
        controller.selectWallpaper('custom', customPath: file.path);
      }
    } catch (_) {
      // Non-fatal file picker cancel/error.
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final pal = CompanionPalette.of(context);
      return FormDialog(
        eyebrow: '星澜画布与氛围特效',
        title: '壁纸画布与内置特效',
        titleIcon: LucideIcons.image,
        width: 650,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '精选内置画布（已随程序本地打包）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: pal.ink,
                  ),
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: () => _importLocal(context),
                  icon: const Icon(LucideIcons.upload, size: 14),
                  label: const Text('导入本地壁纸', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final wp in bundledWallpapers)
                  _WallpaperTile(
                    preset: wp,
                    selected:
                        controller.showStarfield &&
                        controller.wallpaperId == wp.id,
                    onTap: () => controller.selectWallpaper(wp.id),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: glassCard(
                color: pal.cardGlass,
                radius: 14,
                edge: pal.hairline,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '壁纸铺满方式',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: pal.ink,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final opt in const [
                              ('cover', '自适应铺满'),
                              ('contain', '完整不裁切'),
                              ('top', '顶部居中'),
                            ])
                              ChoiceChip(
                                selected: controller.wallpaperFit == opt.$1,
                                label: Text(
                                  opt.$2,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                onSelected: (_) =>
                                    controller.setWallpaperFit(opt.$1),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text(
                        '动态画布效果',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: pal.ink,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final opt in const [
                              ('breathe', '微风呼吸'),
                              ('parallax', '3D 光标视差'),
                              ('cinematic', '光影流转'),
                              ('off', '静态原画'),
                            ])
                              ChoiceChip(
                                selected: controller.wallpaperMotion == opt.$1,
                                label: Text(
                                  opt.$2,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                onSelected: (_) =>
                                    controller.setWallpaperMotion(opt.$1),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text('柔和雾纱浓度（0% 为原画直出）', style: captionStyle(context)),
                      const Spacer(),
                      Text(
                        '${(controller.veilStrength * 100).round()}%',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: pal.accent,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: controller.veilStrength,
                    min: 0.0,
                    max: 1.0,
                    onChanged: controller.setVeilStrength,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  '内置氛围特效（支持自由多选叠加）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: pal.ink,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: controller.clearFx,
                  child: const Text('全部关闭', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final fx in ambientFxCatalog)
                  FilterChip(
                    selected: controller.enabledFx.contains(fx.id),
                    avatar: Icon(fx.icon, size: 14),
                    label: Text(fx.label, style: const TextStyle(fontSize: 12.5)),
                    onSelected: (_) => controller.toggleFx(fx.id),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('特效浓度', style: captionStyle(context)),
                const Spacer(),
                Text(
                  '${(controller.fxIntensity * 100).round()}%',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: pal.accent,
                  ),
                ),
              ],
            ),
            Slider(
              value: controller.fxIntensity,
              min: 0.3,
              max: 1.8,
              onChanged: controller.setFxIntensity,
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      );
    },
  );
}

class _WallpaperTile extends StatelessWidget {
  const _WallpaperTile({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final WallpaperPreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    return BloomTapScale(
      borderRadius: 12,
      hoverScale: 1.03,
      hoverLiftY: -1.5,
      onTap: onTap,
      child: Container(
        width: 140,
        height: 68,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? pal.accent : pal.hairlineStrong,
            width: selected ? 2 : 1,
          ),
          image: DecorationImage(
            image: AssetImage(preset.asset),
            fit: BoxFit.cover,
          ),
        ),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x18000000), Color(0xC8050C1C)],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (preset.isAnimated)
                  Align(
                    alignment: Alignment.topRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xBB0F1D3A),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(color: const Color(0x708CD8FF)),
                      ),
                      child: const Text(
                        '动态',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFB5E6FF),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                Text(
                  preset.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
