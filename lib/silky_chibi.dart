import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'bloom_motion.dart';
import 'forms.dart';
import 'sky_motion.dart';
import 'store.dart';
import 'theme.dart';

class ChibiPreset {
  const ChibiPreset({
    required this.id,
    required this.label,
    required this.asset,
  });

  final String id;
  final String label;
  final String asset;
}

const bundledChibis = <ChibiPreset>[
  ChibiPreset(
    id: 'furina',
    label: '芙宁娜 · 丝滑全身',
    asset: 'assets/chibi/furina_silky_chibi.png',
  ),
  ChibiPreset(
    id: 'ayaka',
    label: '神里绫华 · 丝滑全身',
    asset: 'assets/chibi/ayaka_silky_chibi.png',
  ),
  ChibiPreset(
    id: 'hutao',
    label: '胡桃 · 丝滑全身',
    asset: 'assets/chibi/hutao_silky_chibi.png',
  ),
  ChibiPreset(
    id: 'sticker_ayaka',
    label: '绫华 · 折扇轻笑',
    asset: 'assets/chibi/sticker_ayaka.png',
  ),
  ChibiPreset(
    id: 'sticker_hutao_1',
    label: '胡桃 · 元气出击',
    asset: 'assets/chibi/sticker_hutao_1.png',
  ),
  ChibiPreset(
    id: 'sticker_hutao_2',
    label: '胡桃 · 蝶火眨眼',
    asset: 'assets/chibi/sticker_hutao_2.png',
  ),
  ChibiPreset(
    id: 'sticker_wink',
    label: '灵动眨眼',
    asset: 'assets/chibi/sticker_wink.png',
  ),
  ChibiPreset(
    id: 'sticker_love',
    label: '心动微光',
    asset: 'assets/chibi/sticker_love.png',
  ),
  ChibiPreset(
    id: 'sticker_happy',
    label: '星光微笑',
    asset: 'assets/chibi/sticker_happy.png',
  ),
];

/// Resolves the best bundled or custom chibi image for a partner.
ImageProvider resolvePartnerChibiProvider(
  Record partner,
  ThemeController? controller,
) {
  final id = partner['id'] as int;
  final override = controller?.partnerChibi(id);
  if (override != null && override.isNotEmpty) {
    for (final preset in bundledChibis) {
      if (preset.id == override) return AssetImage(preset.asset);
    }
    final file = File(override);
    if (file.existsSync()) return FileImage(file);
  }
  final name = (partner['name'] as String? ?? '').toLowerCase();
  if (name.contains('绫华') || name.contains('ayaka')) {
    return const AssetImage('assets/chibi/ayaka_silky_chibi.png');
  }
  if (name.contains('胡桃') || name.contains('hutao')) {
    return const AssetImage('assets/chibi/hutao_silky_chibi.png');
  }
  return const AssetImage('assets/chibi/furina_silky_chibi.png');
}

/// Resolves a matching fanart portrait asset for well-known companion names
/// when the partner has no custom avatar file saved yet.
String? defaultFanartAvatarAsset(String name) {
  final lower = name.toLowerCase();
  if (lower.contains('芙宁娜') || lower.contains('furina')) {
    return 'assets/avatars/furina_art.jpg';
  }
  if (lower.contains('绫华') || lower.contains('ayaka')) {
    return 'assets/avatars/ayaka_art.jpg';
  }
  if (lower.contains('胡桃') || lower.contains('hutao')) {
    return 'assets/avatars/hutao_art.jpg';
  }
  return null;
}

enum ChibiPose {
  greeting('01', '轻快问候'),
  drag('02', '轻步 / 拖拽'),
  idle('03', '丝滑呼吸'),
  notify('04', '弹性跳跃'),
  working('05', '专注思考');

  const ChibiPose(this.indexLabel, this.label);
  final String indexLabel;
  final String label;
}

/// 60fps smooth procedural breathing + pendulum sway + spring-bounce chibi view.
/// Uses [SkyMotion.clockOf] for continuous idle choreography so widget tests
/// never hang on infinite tickers, and a one-shot controller for tap bounce.
class SilkyChibiView extends StatefulWidget {
  const SilkyChibiView({
    super.key,
    required this.image,
    this.size = 112,
    this.pose = ChibiPose.idle,
    this.dragTilt = 0,
    this.bounceTrigger = 0,
  });

  final ImageProvider image;
  final double size;
  final ChibiPose pose;
  final double dragTilt;
  final int bounceTrigger;

  @override
  State<SilkyChibiView> createState() => _SilkyChibiViewState();
}

class _SilkyChibiViewState extends State<SilkyChibiView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  double _hoverTilt = 0.0;

  @override
  void didUpdateWidget(covariant SilkyChibiView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bounceTrigger != oldWidget.bounceTrigger &&
        !MediaQuery.disableAnimationsOf(context)) {
      _hop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _hop.dispose();
    super.dispose();
  }

  Widget _buildFrame(double t, double hopProgress) {
    var bobY = math.sin(t * 2.5) * 3.4;
    var breath = math.sin(t * 2.5 - 0.5) * 0.022;
    var sway = math.sin(t * 1.9) * 0.032;

    switch (widget.pose) {
      case ChibiPose.greeting:
        bobY = -math.sin(t * 4.2).abs() * 8.5;
        breath = math.sin(t * 4.2) * 0.036;
        sway = math.sin(t * 4.2) * 0.068;
      case ChibiPose.drag:
        bobY = -math.sin(t * 7.6).abs() * 6.5;
        breath = math.sin(t * 7.6) * 0.03;
        sway = 0.09 + math.sin(t * 3.8) * 0.04;
      case ChibiPose.idle:
        break;
      case ChibiPose.notify:
        final phase = (t * 2.0) % 2.0;
        if (phase < 0.72) {
          final k = math.sin((phase / 0.72) * math.pi);
          bobY = -k * 13.0;
          breath = k * 0.045;
        }
        sway = math.sin(t * 4.8) * 0.055;
      case ChibiPose.working:
        bobY = math.sin(t * 3.4) * 2.4;
        sway = -0.04 + math.sin(t * 3.4) * 0.03;
        breath = math.sin(t * 3.4) * 0.018;
    }

    // One-shot elastic squash-and-launch bounce + celebratory sparkle ring on pat
    var hopY = 0.0;
    var hopSx = 1.0;
    var hopSy = 1.0;
    if (hopProgress > 0 && hopProgress < 1) {
      final arc = math.sin(hopProgress * math.pi);
      hopY = -arc * 18.0;
      if (hopProgress < 0.22) {
        hopSx = 1.10;
        hopSy = 0.90;
      } else {
        hopSx = 1.0 - arc * 0.06;
        hopSy = 1.0 + arc * 0.08;
      }
    }

    final totalSway = sway + widget.dragTilt + _hoverTilt;
    final sx = (1.0 - breath * 0.65) * hopSx;
    final sy = (1.0 + breath) * hopSy;

    return MouseRegion(
      opaque: false,
      onHover: (e) {
        final nx = ((e.localPosition.dx / widget.size) - 0.5) * 0.16;
        if ((nx - _hoverTilt).abs() > 0.008) {
          setState(() => _hoverTilt = nx.clamp(-0.10, 0.10));
        }
      },
      onExit: (_) {
        if (_hoverTilt != 0) setState(() => _hoverTilt = 0);
      },
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            if (hopProgress > 0 && hopProgress < 1)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _ChibiSparkleBurstPainter(hopProgress),
                  ),
                ),
              ),
            Transform.translate(
              offset: Offset(0, bobY + hopY),
              child: Transform.rotate(
                angle: totalSway,
                alignment: Alignment.bottomCenter,
                child: Transform.scale(
                  scaleX: sx,
                  scaleY: sy,
                  alignment: Alignment.bottomCenter,
                  child: Image(
                    image: widget.image,
                    width: widget.size,
                    height: widget.size,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final clock = SkyMotion.clockOf(context);
    final still = MediaQuery.disableAnimationsOf(context);
    if (clock == null || still) {
      return _buildFrame(0, 0);
    }
    return AnimatedBuilder(
      animation: Listenable.merge([clock, _hop]),
      builder: (_, _) => _buildFrame(clock.value, _hop.value),
    );
  }
}

/// Generates a persona- & chat-context-aware whisper line for the companion pet.
String buildContextPetWhisper({
  required Record partner,
  required String? latestMessage,
  required String wallpaperId,
  bool pat = false,
}) {
  final name = (partner['name'] as String? ?? '').toLowerCase();
  final latest = (latestMessage ?? '').toLowerCase();
  final isAyaka = name.contains('绫华') || name.contains('ayaka');
  final isHutao = name.contains('胡桃') || name.contains('hutao');
  final isFurina = name.contains('芙宁娜') || name.contains('furina');

  if (pat) {
    if (isAyaka) return '（轻合折扇，微微颔首）这样轻拍，倒让我有些不好意思呢。';
    if (isHutao) return '哇哈哈抓到你啦！连旁边的小幽灵都被你戳得晃来晃去咯！';
    if (isFurina) return '呀！别总戳我礼帽啦，弹起来的时候裙摆都会跟着飘呢✨';
    return '收到你的轻拍啦，我一直在这里陪着你 ✨';
  }
  if (RegExp(r'(累|困|熬夜|加班|晚安|睡)').hasMatch(latest)) {
    if (isAyaka) return '夜色已深，我为你温着一盏清茶，先歇息片刻吧。';
    if (isHutao) return '哎呀呀可不许累垮了！快伸个大懒腰歇五分钟！';
    return '怎么听起来有点累了？快调暖灯光，先歇五分钟再继续吧✨';
  }
  if (RegExp(r'(壁纸|星空|好看|漂亮|特效)').hasMatch(latest)) {
    if (isAyaka) return '这方风景甚是清雅，令人心境都平和了下来。';
    if (isHutao) return '哇塞这画布真带劲！叠点萤火虫或流星雨简直绝杀！';
    return '这片星澜夜空配得刚刚好，点右上角还能叠加六种氛围特效哦！';
  }
  if (wallpaperId == 'snow') {
    return isAyaka ? '雪落樱梢，仿佛回到了静谧庭院。' : '下雪啦！要不要再打开轻雪特效配一配？';
  }
  if (isAyaka) return '微风拂过檐角，我在桌角轻摇折扇陪着你。';
  if (isHutao) return '哟呼！本堂主正在右下角巡逻，点我气泡就能一起聊！';
  if (isFurina) return '哼哼～换上 60 帧丝滑画风的我，随时准备听你讲今天的故事！';
  return '我在右下角安静陪着你，点我就能随口聊聊 ✨';
}

/// Draggable, context-aware floating companion pet perched over the chat stage.
class FloatingCompanionPet extends StatefulWidget {
  const FloatingCompanionPet({
    super.key,
    required this.partner,
    required this.controller,
    required this.latestMessage,
    required this.onContinueInChat,
    required this.onOpenStudio,
  });

  final Record partner;
  final ThemeController controller;
  final String? latestMessage;
  final ValueChanged<String> onContinueInChat;
  final VoidCallback onOpenStudio;

  @override
  State<FloatingCompanionPet> createState() => _FloatingCompanionPetState();
}

class _FloatingCompanionPetState extends State<FloatingCompanionPet> {
  double _right = 18;
  double _bottom = 112;
  double _dragTilt = 0;
  bool _hovered = false;
  int _bounce = 0;
  String? _bubbleText;
  ChibiPose _pose = ChibiPose.idle;

  void _speak({bool pat = false}) {
    final text = buildContextPetWhisper(
      partner: widget.partner,
      latestMessage: widget.latestMessage,
      wallpaperId: widget.controller.wallpaperId,
      pat: pat,
    );
    setState(() {
      _bubbleText = text;
      _bounce++;
      _pose = pat ? ChibiPose.notify : ChibiPose.greeting;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final img = resolvePartnerChibiProvider(widget.partner, widget.controller);
    return Positioned(
      right: _right,
      bottom: _bottom,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_bubbleText != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: BloomTapScale(
                  borderRadius: 16,
                  hoverScale: 1.02,
                  onTap: () {
                    final text = _bubbleText!;
                    setState(() => _bubbleText = null);
                    widget.onContinueInChat(text);
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 230),
                    child: GlassSurface(
                      radius: 16,
                      blur: 20,
                      color: pal.modalSurface,
                      edge: pal.hairlineStrong,
                      shadows: pal.bubbleShadows,
                      padding: const EdgeInsets.fromLTRB(11, 8, 11, 7),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _bubbleText!,
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.45,
                              color: pal.ink,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '点击填入输入框继续聊 ↗',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: pal.accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: () => setState(() => _bubbleText = null),
                                child: Icon(
                                  LucideIcons.x,
                                  size: 11,
                                  color: pal.muted,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: _hovered ? 1 : 0,
              child: IgnorePointer(
                ignoring: !_hovered,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: GlassSurface(
                    radius: 99,
                    blur: 16,
                    color: pal.modalSurface,
                    edge: pal.hairline,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MiniPetAction(
                          icon: LucideIcons.messageCircle,
                          label: '聊聊',
                          onTap: () => _speak(pat: false),
                        ),
                        _MiniPetAction(
                          icon: LucideIcons.sparkles,
                          label: '贴贴',
                          onTap: () => _speak(pat: true),
                        ),
                        _MiniPetAction(
                          icon: LucideIcons.palette,
                          label: '换装',
                          onTap: widget.onOpenStudio,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            GestureDetector(
              onTap: () => _speak(pat: true),
              onDoubleTap: widget.onOpenStudio,
              onPanUpdate: (d) {
                final sz = MediaQuery.sizeOf(context);
                setState(() {
                  _right = (_right - d.delta.dx).clamp(8.0, sz.width - 140);
                  _bottom = (_bottom - d.delta.dy).clamp(72.0, sz.height - 160);
                  _dragTilt = (d.delta.dx * 0.024).clamp(-0.28, 0.28);
                  _pose = ChibiPose.drag;
                });
              },
              onPanEnd: (_) => setState(() {
                _dragTilt = 0;
                _pose = ChibiPose.idle;
                _bounce++;
              }),
              child: Tooltip(
                message: '点击互动 · 拖拽移动 · 双击打开角色展示室',
                child: SilkyChibiView(
                  image: img,
                  size: 100,
                  pose: _pose,
                  dragTilt: _dragTilt,
                  bounceTrigger: _bounce,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniPetAction extends StatelessWidget {
  const _MiniPetAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11.5, color: pal.accent),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.8,
                color: pal.ink,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Editorial "— 角色展示室" Studio Dialog for switching / importing silky chibis.
Future<void> showCharacterStudioDialog(
  BuildContext context, {
  required Record partner,
  required ThemeController controller,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      _CharacterStudioDialog(partner: partner, controller: controller),
);

class _CharacterStudioDialog extends StatefulWidget {
  const _CharacterStudioDialog({
    required this.partner,
    required this.controller,
  });

  final Record partner;
  final ThemeController controller;

  @override
  State<_CharacterStudioDialog> createState() => _CharacterStudioDialogState();
}

class _CharacterStudioDialogState extends State<_CharacterStudioDialog> {
  ChibiPose _pose = ChibiPose.greeting;
  int _bounce = 0;

  Future<void> _importLocal() async {
    try {
      const group = XTypeGroup(
        label: '透明立绘 / 动图',
        extensions: ['png', 'webp', 'gif', 'jpg', 'jpeg'],
      );
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file != null) {
        widget.controller.setPartnerChibi(
          widget.partner['id'] as int,
          file.path,
        );
        setState(() => _bounce++);
      }
    } catch (_) {
      // Ignore file picker cancellation.
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final pal = CompanionPalette.of(context);
      final id = widget.partner['id'] as int;
      final selectedId = widget.controller.partnerChibi(id);
      final img = resolvePartnerChibiProvider(
        widget.partner,
        widget.controller,
      );
      return FormDialog(
        eyebrow: '角色展示室 · 60fps 丝滑小人',
        title: widget.partner['name'] as String,
        titleIcon: LucideIcons.sparkles,
        width: 720,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 164,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('互动姿态', style: captionStyle(context)),
                      const SizedBox(height: 8),
                      for (final p in ChibiPose.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: BloomTapScale(
                            borderRadius: 11,
                            hoverScale: 1.02,
                            onTap: () => setState(() {
                              _pose = p;
                              _bounce++;
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(11),
                                color: _pose == p
                                    ? pal.selectedFill
                                    : Colors.transparent,
                                border: Border.all(
                                  color: _pose == p
                                      ? pal.accent.withValues(alpha: 0.35)
                                      : Colors.transparent,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Text(
                                    p.indexLabel,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: pal.muted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      p.label,
                                      style: TextStyle(
                                        fontSize: 12.8,
                                        fontWeight: _pose == p
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color: _pose == p
                                            ? pal.ink
                                            : pal.muted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '常驻悬浮小人',
                              style: captionStyle(context, color: pal.ink),
                            ),
                          ),
                          Switch(
                            value: widget.controller.showDeskPet,
                            onChanged: widget.controller.setShowDeskPet,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    children: [
                      GestureDetector(
                        onTap: () => setState(() => _bounce++),
                        child: Container(
                          height: 236,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: pal.hairline),
                            gradient: RadialGradient(
                              colors: [
                                pal.selectedFill.withValues(alpha: 0.6),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SilkyChibiView(
                                image: img,
                                size: 164,
                                pose: _pose,
                                bounceTrigger: _bounce,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '正在演示 · ${_pose.label}（点击角色试试弹性跳跃）',
                                style: captionStyle(context),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text(
                            '高清小人与光滑表情包',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pal.ink,
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () {
                              widget.controller.setPartnerChibi(id, null);
                              setState(() => _bounce++);
                            },
                            child: const Text(
                              '恢复默认',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                          const SizedBox(width: 4),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 34),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                            ),
                            onPressed: _importLocal,
                            icon: const Icon(LucideIcons.upload, size: 14),
                            label: const Text(
                              '导入 PNG / GIF',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 54,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: bundledChibis.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, i) {
                            final preset = bundledChibis[i];
                            final active = selectedId == preset.id;
                            return Tooltip(
                              message: preset.label,
                              child: BloomTapScale(
                                borderRadius: 13,
                                hoverScale: 1.06,
                                onTap: () {
                                  widget.controller.setPartnerChibi(
                                    id,
                                    preset.id,
                                  );
                                  setState(() => _bounce++);
                                },
                                child: Container(
                                  width: 52,
                                  height: 52,
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(13),
                                    color: pal.cardGlass,
                                    border: Border.all(
                                      color: active
                                          ? pal.accent
                                          : pal.hairlineStrong,
                                      width: active ? 2 : 1,
                                    ),
                                  ),
                                  child: Image.asset(
                                    preset.asset,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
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

class _ChibiSparkleBurstPainter extends CustomPainter {
  const _ChibiSparkleBurstPainter(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = (1.0 - progress).clamp(0.0, 1.0);
    if (alpha <= 0.02) return;
    final center = Offset(size.width * 0.5, size.height * 0.42);
    final radius = size.width * (0.28 + progress * 0.36);
    final colors = const [
      Color(0xFF9BE0FF),
      Color(0xFFFFD8A6),
      Color(0xFFD5C8FF),
      Color(0xFFFFB8D6),
    ];
    for (var i = 0; i < 6; i++) {
      final angle = i * (math.pi / 3) - math.pi / 6 + progress * 0.45;
      final pt = Offset(
        center.dx + math.cos(angle) * radius,
        center.dy + math.sin(angle) * radius * 0.82 - progress * 10,
      );
      final r = (3.8 - progress * 2.2).clamp(1.0, 4.0);
      final paint = Paint()..color = colors[i % colors.length].withValues(alpha: alpha * 0.9);
      final p = Path()
        ..moveTo(pt.dx, pt.dy - r * 1.5)
        ..lineTo(pt.dx + r * 0.42, pt.dy - r * 0.42)
        ..lineTo(pt.dx + r * 1.5, pt.dy)
        ..lineTo(pt.dx + r * 0.42, pt.dy + r * 0.42)
        ..lineTo(pt.dx, pt.dy + r * 1.5)
        ..lineTo(pt.dx - r * 0.42, pt.dy + r * 0.42)
        ..lineTo(pt.dx - r * 1.5, pt.dy)
        ..lineTo(pt.dx - r * 0.42, pt.dy - r * 0.42)
        ..close();
      canvas.drawPath(p, paint);
    }
  }

  @override
  bool shouldRepaint(_ChibiSparkleBurstPainter old) => old.progress != progress;
}
