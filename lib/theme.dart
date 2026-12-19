import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'ambient_fx.dart';
import 'bloom_motion.dart';
import 'sky_motion.dart';
import 'theme_palette.dart';

export 'theme_palette.dart';

const canvas = Color(0xFF040B18),
    glassRail = Color(0x8A061122),
    islandGlass = Color(0x8A061122),
    glassHeader = Color(0x66050F20),
    glassComposer = Color(0xAC071326),
    bubblePartner = Color(0xA8061226),
    whisperRim = Color(0x16E2F0FF);
const surface = Color(0xEA0B1930),
    rail = Color(0xB8081428),
    ink = Color(0xFFF3F8FF),
    muted = Color(0xFF9EB4D1),
    subtle = Color(0xFF6F86A6);
const accent = Color(0xFF8CD8FF),
    accentDeep = Color(0xFF2B7CE8),
    accentBright = Color(0xFF4AB8F5),
    warmGold = Color(0xFFFFD39C),
    lavender = Color(0xFFC8C2FF);
const danger = Color(0xFFFF8DA1),
    dangerSolid = Color(0xFFD64566),
    hairline = Color(0x1CE0F0FF),
    hairlineStrong = Color(0x36C8E6FF),
    glassHover = Color(0x16B8E2FF),
    glassSelected = Color(0x247CCBFF);
const border = hairline, leaf = glassSelected, cardGlass = Color(0x9E081529);
const orbitColors = [
  Color(0xff7ee3d3),
  Color(0xfff5c792),
  Color(0xff8ccbff),
  Color(0xfff4a9ca),
  Color(0xffc7bfff),
];
const moonRing = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xfffff6e6), Color(0xff9ce0ff), Color(0xff3a5c94)],
);
const starfall = AssetImage('assets/starfall.png');
const panelRadius = 16.0;
const pageGutter = 24.0;
const chatWidth = 824.0;
const bodyText = TextStyle(fontSize: 15, height: 1.62, color: ink);
const caption = TextStyle(fontSize: 12, color: muted);
const _white = Color(0xfff8fcff);
const _track = Color(0x88051020);
const motionCurve = Curves.easeOutCubic;

Duration motionDuration(
  BuildContext context, [
  Duration normal = const Duration(milliseconds: 220),
]) => MediaQuery.disableAnimationsOf(context) ? Duration.zero : normal;

BoxDecoration glassCard({
  Color color = cardGlass,
  double radius = 14,
  Color edge = hairline,
  List<BoxShadow>? shadows,
}) => BoxDecoration(
  color: color,
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: edge),
  boxShadow: shadows,
);

TextStyle bodyStyle(BuildContext context, {Color? color}) => TextStyle(
  fontSize: 15,
  height: 1.62,
  color: color ?? CompanionPalette.of(context).ink,
);

TextStyle captionStyle(BuildContext context, {Color? color}) => TextStyle(
  fontSize: 12,
  color: color ?? CompanionPalette.of(context).muted,
);

Widget navHighlight(bool selected, Widget child) => Builder(
  builder: (context) {
    final pal = CompanionPalette.of(context);
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        child,
        IgnorePointer(
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            curve: motionCurve,
            opacity: selected ? 1 : 0,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              width: 3.2,
              height: selected ? 18 : 6,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                color: pal.accent,
                boxShadow: [
                  BoxShadow(
                    color: pal.accentBright.withValues(
                      alpha: pal.isDark ? 0.75 : 0.4,
                    ),
                    blurRadius: 8,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  },
);

Widget editorialEyebrow(
  String text, {
  Color? color,
  bool dot = false,
}) => Builder(
  builder: (context) {
    final c = color ?? CompanionPalette.of(context).accent;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot)
          starDot(c, size: 5.5)
        else
          Container(
            width: 14,
            height: 1.5,
            decoration: BoxDecoration(
              color: c.withValues(alpha: .72),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.withValues(alpha: .94),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: .6,
            ),
          ),
        ),
      ],
    );
  },
);

class StatusPulseDot extends StatelessWidget {
  const StatusPulseDot({
    super.key,
    this.color = accent,
    this.size = 6.5,
    this.active = true,
  });
  final Color color;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final clock = active ? SkyMotion.clockOf(context) : null;
    if (clock == null || MediaQuery.disableAnimationsOf(context)) {
      return starDot(color, size: size);
    }
    return ValueListenableBuilder<double>(
      valueListenable: clock,
      builder: (_, seconds, _) {
        final t = .5 + .5 * math.sin(seconds * 2 * math.pi / 2.6);
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: .72 + .28 * t),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: .35 + .40 * t),
                blurRadius: 4 + 6 * t,
              ),
            ],
          ),
        );
      },
    );
  }
}

class FadeSlideIn extends StatefulWidget {
  const FadeSlideIn({
    super.key,
    required this.child,
    this.animate = true,
    this.duration = const Duration(milliseconds: 180),
    this.offsetY = 4,
  });
  final Widget child;
  final bool animate;
  final Duration duration;
  final double offsetY;

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.animate || MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.animate || MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (_, child) {
        final raw = _controller.value;
        final opacity = Curves.easeOut.transform(raw).clamp(0.0, 1.0);
        final spring = Curves.easeOutBack.transform(raw);
        final scale = 0.965 + 0.035 * spring;
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, (widget.offsetY + 4) * (1 - spring)),
            child: Transform.scale(scale: scale, child: child),
          ),
        );
      },
    );
  }
}

class GlassAccordion extends StatefulWidget {
  const GlassAccordion({
    super.key,
    this.index,
    required this.title,
    this.subtitle,
    this.icon,
    required this.children,
    this.initiallyExpanded = false,
  });
  final String? index;
  final String title;
  final String? subtitle;
  final IconData? icon;
  final List<Widget> children;
  final bool initiallyExpanded;

  @override
  State<GlassAccordion> createState() => _GlassAccordionState();
}

class _GlassAccordionState extends State<GlassAccordion> {
  late bool _open = widget.initiallyExpanded;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final duration = motionDuration(context, const Duration(milliseconds: 220));
    final pal = CompanionPalette.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: _open
              ? Color.alphaBlend(pal.selectedFill, pal.cardGlass)
              : _hovered
              ? Color.alphaBlend(pal.hoverFill, pal.cardGlass)
              : pal.cardGlass,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: _open ? pal.hairlineStrong : pal.hairline,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => setState(() => _open = !_open),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      if (widget.index != null) ...[
                        SizedBox(
                          width: 24,
                          child: Text(
                            widget.index!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: _open ? pal.accent : pal.subtle,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (widget.icon != null) ...[
                        Icon(
                          widget.icon,
                          size: 17,
                          color: _open ? pal.accent : pal.muted,
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.title,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: pal.ink,
                              ),
                            ),
                            if (widget.subtitle != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  widget.subtitle!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: pal.muted,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ),
                      AnimatedRotation(
                        duration: duration,
                        curve: motionCurve,
                        turns: _open ? .5 : 0,
                        child: Icon(
                          LucideIcons.chevronDown,
                          size: 17,
                          color: _open ? pal.accent : pal.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              AnimatedSize(
                duration: duration,
                curve: motionCurve,
                alignment: Alignment.topCenter,
                child: _open
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Divider(
                            height: 1,
                            indent: 14,
                            endIndent: 14,
                            color: pal.hairline,
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: widget.children,
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget segmentTrack(Widget child) => Builder(
  builder: (context) {
    final pal = CompanionPalette.of(context);
    return Container(
      decoration: glassCard(
        color: pal.isDark ? _track : pal.hoverFill,
        radius: 12,
        edge: pal.hairline,
      ),
      padding: const EdgeInsets.all(3),
      child: child,
    );
  },
);
Widget starDot(Color color, {double size = 6}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    shape: BoxShape.circle,
    color: color,
    boxShadow: [BoxShadow(color: color.withValues(alpha: .5), blurRadius: 6)],
  ),
);

class GlassSurface extends StatelessWidget {
  const GlassSurface({
    required this.child,
    this.color,
    this.blur = 20,
    this.radius = 0,
    this.edge,
    this.focus = false,
    this.padding = EdgeInsets.zero,
    this.shadows,
    super.key,
  });
  final Widget child;
  final Color? color, edge;
  final double blur, radius;
  final bool focus;
  final EdgeInsetsGeometry padding;
  final List<BoxShadow>? shadows;

  Color _resolveFill(CompanionPalette pal) {
    final c = color;
    if (c == null || c == glassRail || c == islandGlass) return pal.islandGlass;
    if (c == cardGlass) return pal.cardGlass;
    if (c == glassComposer) return pal.composerGlass;
    if (c == bubblePartner) return pal.bubblePartner;
    return c;
  }

  Color _resolveEdge(CompanionPalette pal) {
    final e = edge;
    if (e == null || e == hairline) return pal.hairline;
    if (e == whisperRim) return pal.whisperRim;
    if (e == hairlineStrong) return pal.hairlineStrong;
    return e;
  }

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final clear =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.sizeOf(context).width < 720;
    final fill = _resolveFill(pal);
    final rimEdge = _resolveEdge(pal);
    final corners = BorderRadius.circular(radius);
    final resolvedFill = clear
        ? Color.alphaBlend(fill, pal.islandSolid)
        : fill;
    final content = AnimatedContainer(
      duration: motionDuration(context, const Duration(milliseconds: 240)),
      curve: motionCurve,
      padding: padding,
      color: resolvedFill,
      child: child,
    );
    final baseShadows = shadows ?? (radius > 0 ? pal.islandShadows : null);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: corners,
        boxShadow: focus
            ? [
                ...?baseShadows,
                BoxShadow(
                  color: pal.accentBright.withValues(
                    alpha: pal.isDark ? 0.24 : 0.20,
                  ),
                  blurRadius: 24,
                  spreadRadius: 1,
                ),
              ]
            : baseShadows,
      ),
      child: ClipRRect(
        borderRadius: corners,
        child: CustomPaint(
          foregroundPainter: _Rim(
            radius,
            focus ? pal.accent.withValues(alpha: 0.65) : rimEdge,
            focus ? 1.25 : 1,
            pal.isDark ? const Color(0x22FFFFFF) : const Color(0xBBFFFFFF),
          ),
          child: clear || blur == 0
              ? content
              : BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                  child: content,
                ),
        ),
      ),
    );
  }
}

class _Rim extends CustomPainter {
  const _Rim(this.radius, this.edge, this.width, this.specular);
  final double radius, width;
  final Color edge;
  final Color specular;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(width / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.alphaBlend(specular, edge), edge, edge],
          stops: const [0, .28, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim old) =>
      edge != old.edge ||
      radius != old.radius ||
      width != old.width ||
      specular != old.specular;
}

bool _hot(Set<WidgetState> s) =>
    s.contains(WidgetState.hovered) || s.contains(WidgetState.focused);
bool _on(Set<WidgetState> s) => s.contains(WidgetState.selected);
const _pill = StadiumBorder();
ButtonStyle microPillStyle({Color color = accent}) => TextButton.styleFrom(
  foregroundColor: color,
  iconColor: color,
  backgroundColor: color.withValues(alpha: .085),
  side: BorderSide(color: color.withValues(alpha: .17)),
  minimumSize: const Size(0, 26),
  padding: const EdgeInsets.symmetric(horizontal: 10),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  shape: _pill,
  textStyle: const TextStyle(
    fontFamily: 'Microsoft YaHei UI',
    fontSize: 12,
    fontWeight: FontWeight.w500,
  ),
  iconSize: 14,
);
final dangerStyle = OutlinedButton.styleFrom(
  shape: _pill,
  foregroundColor: const Color(0xffffb6c4),
  iconColor: const Color(0xffffb6c4),
  backgroundColor: const Color(0x1eff7a95),
  side: const BorderSide(color: Color(0x4dff8fa6)),
  overlayColor: danger,
);
final primaryPill =
    FilledButton.styleFrom(
      shape: _pill,
      shadowColor: const Color(0x664ab8f5),
      elevation: 2,
      side: const BorderSide(color: Color(0x33FFFFFF), width: 1),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      minimumSize: const Size(0, 40),
      foregroundColor: Colors.white,
    ).copyWith(
      backgroundBuilder: (context, states, child) {
        if (states.contains(WidgetState.disabled)) return child!;
        final pal = CompanionPalette.of(context);
        final pressed = states.contains(WidgetState.pressed);
        final hot = _hot(states);
        return DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(99),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: pressed
                  ? [pal.accentDeep, pal.bubbleUserStart]
                  : hot
                  ? [pal.accentBright, pal.bubbleUserEnd]
                  : [pal.bubbleUserStart, pal.bubbleUserEnd],
            ),
            boxShadow: hot
                ? [
                    BoxShadow(
                      color: pal.bubbleUserStart.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: child,
        );
      },
    );
ThemeData companionTheme([CompanionPalette pal = CompanionPalette.starlight]) {
  final corners = BorderRadius.circular(12);
  final outline = OutlineInputBorder(
    borderRadius: corners,
    borderSide: BorderSide(color: pal.hairline),
  );
  final button = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(11),
  );
  final selected = WidgetStateProperty.resolveWith<Color>(
    (s) => _on(s)
        ? pal.selectedFill
        : _hot(s)
        ? pal.hoverFill
        : pal.isDark
        ? const Color(0x0FB8DEFF)
        : pal.hoverFill.withValues(alpha: 0.55),
  );
  final segmentEdge = WidgetStateBorderSide.resolveWith(
    (s) => BorderSide(
      color: _on(s) ? pal.accent.withValues(alpha: 0.45) : pal.hairline,
    ),
  );
  final label = WidgetStateTextStyle.resolveWith(
    (s) => TextStyle(
      fontFamily: 'Microsoft YaHei UI',
      color: _on(s) ? pal.ink : pal.muted,
      fontSize: 13,
      fontWeight: _on(s) ? FontWeight.w600 : FontWeight.w500,
    ),
  );
  final trackOff = pal.isDark ? _track : pal.hairlineStrong.withValues(alpha: 0.35);
  return ThemeData(
    extensions: [pal],
    colorScheme: ColorScheme.fromSeed(
      seedColor: pal.accent,
      brightness: pal.brightness,
      primary: pal.accent,
      onPrimary: pal.isDark ? pal.canvas : Colors.white,
      secondary: pal.lavender,
      secondaryContainer: pal.selectedFill,
      onSecondaryContainer: pal.ink,
      surfaceContainerHighest: pal.selectedFill,
      surfaceContainer: pal.islandSolid,
      surface: pal.modalSurface,
      onSurface: pal.ink,
      onSurfaceVariant: pal.muted,
      outline: pal.hairlineStrong,
      error: pal.danger,
      onError: Colors.white,
    ),
    scaffoldBackgroundColor: pal.canvas,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    splashFactory: NoSplash.splashFactory,
    dividerColor: pal.hairline,
    dividerTheme: DividerThemeData(color: pal.hairline, thickness: 1),
    focusColor: pal.accent.withValues(alpha: 0.25),
    hoverColor: pal.hoverFill,
    highlightColor: pal.selectedFill,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: pal.isDark
          ? const Color(0x94051122)
          : pal.hoverFill.withValues(alpha: 0.72),
      hintStyle: TextStyle(color: pal.subtle, fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: pal.accent.withValues(alpha: 0.72), width: 1.3),
      ),
    ),
    iconTheme: IconThemeData(size: 18, color: pal.muted),
    iconButtonTheme: IconButtonThemeData(
      style:
          IconButton.styleFrom(
            shape: button,
            minimumSize: const Size.square(34),
            padding: const EdgeInsets.all(7),
            iconSize: 18,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            focusColor: pal.selectedFill,
          ).copyWith(
            foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled)
                  ? pal.subtle
                  : _on(s)
                  ? pal.accent
                  : _hot(s)
                  ? pal.ink
                  : pal.muted,
            ),
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => _on(s)
                  ? pal.selectedFill
                  : _hot(s)
                  ? pal.hoverFill
                  : Colors.transparent,
            ),
            side: WidgetStateProperty.resolveWith(
              (s) => BorderSide(
                color: _on(s)
                    ? pal.accent.withValues(alpha: 0.35)
                    : _hot(s)
                    ? pal.hairline
                    : Colors.transparent,
              ),
            ),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: button,
        minimumSize: const Size(0, 34),
        foregroundColor: pal.accent,
        overlayColor: pal.muted,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 300),
      decoration: glassCard(
        color: pal.menuSurface,
        radius: 10,
        edge: pal.hairlineStrong,
      ).copyWith(
        boxShadow: [
          BoxShadow(
            color: pal.shadowColor.withValues(alpha: pal.isDark ? 0.45 : 0.12),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      textStyle: TextStyle(
        color: pal.ink,
        fontSize: 12.5,
        fontFamily: 'Microsoft YaHei UI',
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            minimumSize: const Size(0, 40),
            shape: button,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            textStyle: const TextStyle(
              fontFamily: 'Microsoft YaHei UI',
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            foregroundColor: _white,
            disabledForegroundColor: pal.subtle,
            side: BorderSide(
              color: pal.isDark
                  ? const Color(0x38CBEBFF)
                  : Colors.transparent,
            ),
            shadowColor: pal.accentBright.withValues(alpha: 0.4),
          ).copyWith(
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled)
                  ? pal.hoverFill
                  : s.contains(WidgetState.pressed)
                  ? pal.accentDeep
                  : _hot(s)
                  ? pal.accentBright
                  : pal.bubbleUserStart,
            ),
            elevation: WidgetStateProperty.resolveWith((s) => _hot(s) ? 4 : 0),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size(0, 36),
            shape: button,
            foregroundColor: pal.ink,
            iconColor: pal.accent,
            textStyle: const TextStyle(
              fontFamily: 'Microsoft YaHei UI',
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
          ).copyWith(
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.pressed)
                  ? pal.selectedFill
                  : _hot(s)
                  ? pal.hoverFill
                  : pal.isDark
                  ? const Color(0x16B8DEFF)
                  : pal.cardGlass,
            ),
            side: WidgetStateProperty.resolveWith(
              (s) => BorderSide(
                color: _hot(s) ? pal.accent.withValues(alpha: 0.45) : pal.hairlineStrong,
              ),
            ),
          ),
    ),
    chipTheme: ChipThemeData(
      color: selected,
      side: segmentEdge,
      labelStyle: label.resolve({}),
      secondaryLabelStyle: label.resolve({WidgetState.selected}),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      checkmarkColor: pal.accent,
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(button),
        side: segmentEdge,
        backgroundColor: selected,
        textStyle: label,
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => _on(s) ? pal.ink : pal.muted,
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 33)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    switchTheme: SwitchThemeData(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? Colors.transparent : pal.hairlineStrong,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? pal.bubbleUserStart : trackOff,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? _white : (pal.isDark ? pal.muted : Colors.white),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: BorderSide(color: pal.hairlineStrong, width: 1.2),
      checkColor: const WidgetStatePropertyAll(_white),
      fillColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? pal.bubbleUserStart : trackOff,
      ),
    ),
    dialogTheme: DialogThemeData(
      barrierColor: pal.isDark
          ? const Color(0xAB020815)
          : const Color(0x520F172A),
      backgroundColor: pal.modalSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: pal.hairlineStrong),
      ),
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: pal.menuSurface,
      elevation: 12,
      shadowColor: pal.shadowColor.withValues(alpha: pal.isDark ? 0.5 : 0.14),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.hairlineStrong),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: pal.menuSurface,
      contentTextStyle: TextStyle(color: pal.ink),
      behavior: SnackBarBehavior.floating,
      shape: button.copyWith(side: BorderSide(color: pal.hairlineStrong)),
    ),
  );
}

class NightSky extends StatefulWidget {
  const NightSky({super.key, required this.child, this.chat = false});
  final Widget child;
  final bool chat;

  @override
  State<NightSky> createState() => _NightSkyState();
}

class _NightSkyState extends State<NightSky> {
  Offset _pointerNorm = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    final showStarfield =
        themeCtrl?.showStarfield ?? pal.useStarfieldByDefault;
    final motion = themeCtrl?.wallpaperMotion ??
        ((themeCtrl?.autoAnimateWallpaper ?? true) ? 'breathe' : 'off');
    final isAnimatedPreset = bundledWallpapers.any(
      (w) => w.id == (themeCtrl?.wallpaperId ?? 'starfall') && w.isAnimated,
    );
    final veil = (themeCtrl?.veilStrength ?? 0.16).clamp(0.0, 1.0);
    final enabledFx = themeCtrl?.enabledFx ?? const <String>{};
    final fxIntensity = themeCtrl?.fxIntensity ?? 1.0;
    final still = MediaQuery.disableAnimationsOf(context);

    final wallpaperStack = Stack(
      fit: StackFit.expand,
      children: [
        SkyBackdrop(chat: widget.chat),
        if (!still && motion == 'cinematic') const _CinematicLightSweep(),
        if (!pal.isDark)
          // Translucent porcelain mist veil: keeps wallpapers vividly visible
          // while ensuring effortless light-mode glass readability.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  pal.canvas.withValues(alpha: (0.14 + veil * 0.62).clamp(0.08, 0.72)),
                  pal.ambientOrbA.withValues(alpha: (0.08 + veil * 0.44).clamp(0.04, 0.56)),
                  pal.ambientOrbC.withValues(alpha: (0.12 + veil * 0.58).clamp(0.08, 0.68)),
                ],
              ),
            ),
          )
        else if (pal.id == AppPaletteId.obsidian)
          DecoratedBox(
            decoration: BoxDecoration(
              color: pal.canvas.withValues(alpha: (0.12 + veil * 0.52).clamp(0.06, 0.68)),
            ),
          )
        else if (veil > 0.01)
          // Starlight dark mode: crystal clarity by default (~4.5% tint),
          // adjustable smoothly via the veil slider.
          DecoratedBox(
            decoration: BoxDecoration(
              color: pal.canvas.withValues(alpha: (veil * 0.28).clamp(0.0, 0.42)),
            ),
          ),
      ],
    );

    Widget bgLayer;
    if (!showStarfield) {
      bgLayer = const Positioned.fill(
        child: BloomAmbientBackdrop(showStarfield: false),
      );
    } else if (!still && motion == 'parallax') {
      bgLayer = Positioned.fill(
        left: -14,
        right: -14,
        top: -10,
        bottom: -10,
        child: AnimatedSlide(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          offset: Offset(_pointerNorm.dx * 0.012, _pointerNorm.dy * 0.012),
          child: wallpaperStack,
        ),
      );
    } else if (!still && motion == 'breathe' && !isAnimatedPreset) {
      bgLayer = Positioned.fill(
        left: -10,
        right: -10,
        top: -6,
        bottom: -6,
        child: SkyDrift(chat: widget.chat, child: wallpaperStack),
      );
    } else {
      // Exact 1:1 edge-to-edge framing without artificial zoom/crop!
      bgLayer = Positioned.fill(child: wallpaperStack);
    }

    final content = Stack(
      fit: StackFit.expand,
      children: [
        bgLayer,
        if (enabledFx.isNotEmpty)
          Positioned.fill(
            child: AmbientFxLayer(enabledFx: enabledFx, intensity: fxIntensity),
          ),
        widget.child,
      ],
    );

    if (still || motion != 'parallax') return content;
    return MouseRegion(
      opaque: false,
      onHover: (event) {
        final sz = MediaQuery.sizeOf(context);
        if (sz.width <= 0 || sz.height <= 0) return;
        final nx = ((event.position.dx / sz.width) - 0.5) * 2.0;
        final ny = ((event.position.dy / sz.height) - 0.5) * 2.0;
        if ((nx - _pointerNorm.dx).abs() > 0.02 ||
            (ny - _pointerNorm.dy).abs() > 0.02) {
          setState(() => _pointerNorm = Offset(nx, ny));
        }
      },
      child: content,
    );
  }
}

class _CinematicLightSweep extends StatelessWidget {
  const _CinematicLightSweep();

  @override
  Widget build(BuildContext context) {
    final clock = SkyMotion.clockOf(context);
    if (clock == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: ValueListenableBuilder<double>(
        valueListenable: clock,
        builder: (_, seconds, _) {
          final wave = math.sin(seconds * 0.42);
          return DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment(-0.8 + wave * 0.65, -1.0),
                end: Alignment(0.8 + wave * 0.45, 1.0),
                colors: const [
                  Color(0x1C7CCBFF),
                  Color(0x00FFFFFF),
                  Color(0x18FFD39C),
                ],
                stops: const [0.0, 0.52, 1.0],
              ),
            ),
          );
        },
      ),
    );
  }
}

class SkyBackdrop extends StatelessWidget {
  const SkyBackdrop({super.key, this.universe = false, this.chat = false});
  final bool universe, chat;

  @override
  Widget build(BuildContext context) {
    final themeCtrl = ThemeScope.maybeOf(context);
    final isStarfall =
        universe || (themeCtrl?.wallpaperId ?? 'starfall') == 'starfall';
    final motion = themeCtrl?.wallpaperMotion ?? 'breathe';
    final playAnimated =
        !universe &&
        SkyMotion.clockOf(context) != null &&
        !MediaQuery.disableAnimationsOf(context) &&
        motion != 'off' &&
        (themeCtrl?.autoAnimateWallpaper ?? true);
    final image = universe
        ? starfall
        : resolveWallpaperProvider(themeCtrl, animated: playAnimated);
    final fitMode = universe ? 'cover' : (themeCtrl?.wallpaperFit ?? 'cover');
    final boxFit = fitMode == 'contain' ? BoxFit.contain : BoxFit.cover;
    final alignment = universe
        ? const Alignment(.35, .25)
        : fitMode == 'top'
        ? Alignment.topCenter
        : (isStarfall ? const Alignment(.32, .15) : Alignment.center);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (universe) const ColoredBox(color: Color(0xff081025)),
                if (!universe && fitMode == 'contain') ...[
                  // Ambient blurred fill behind full-frame uncropped wallpaper
                  ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                    child: Image(
                      image: resolveWallpaperProvider(
                        themeCtrl,
                        animated: false,
                      ),
                      fit: BoxFit.cover,
                      alignment: Alignment.center,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                  const ColoredBox(color: Color(0x55040A18)),
                ],
                Opacity(
                  opacity: universe ? .78 : 1.0,
                  child: Image(
                    image: image,
                    fit: boxFit,
                    alignment: alignment,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.high,
                  ),
                ),
                // Whisper-light edge-only readability vignette (keeps center 100% crisp & vivid)
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: universe
                        ? null
                        : chat
                        ? const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x2E020B1C),
                              Color(0x00020B1C),
                              Color(0x00020B1C),
                              Color(0x38020B1C),
                            ],
                            stops: [0, .20, .80, 1],
                          )
                        : const LinearGradient(
                            colors: [
                              Color(0x4C020B1C),
                              Color(0x20020B1C),
                              Color(0x00061124),
                            ],
                            stops: [0, .32, .72],
                          ),
                  ),
                ),
              ],
            ),
          ),
          if (isStarfall)
            SkyLights(dim: chat, galaxy: !universe, alignment: alignment),
        ],
      ),
    );
  }
}

class CompanionBrand extends StatelessWidget {
  const CompanionBrand({super.key});
  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CustomPaint(size: Size.square(28), painter: _OrbitalBrandMark()),
        const SizedBox(width: 9),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '星澜',
              style: TextStyle(
                fontSize: 15.5,
                height: 1.1,
                fontWeight: FontWeight.w700,
                color: pal.ink,
                letterSpacing: 0.6,
              ),
            ),
            Text(
              'ASTRALIS',
              style: TextStyle(
                fontSize: 8.5,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: pal.muted,
                letterSpacing: 1.6,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// Finalized Option G1 (Orbital Cut Balanced): deep obsidian squircle,
// 38-degree Swiss-sliced celestial monolith, and warm champagne companion orb.
class _OrbitalBrandMark extends CustomPainter {
  const _OrbitalBrandMark();
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 256;
    canvas.save();
    canvas.scale(s);

    final bgRect = const Rect.fromLTWH(4, 4, 248, 248);
    final squircle = RRect.fromRectAndRadius(bgRect, const Radius.circular(56));
    canvas.save();
    canvas.clipRRect(squircle);
    canvas.drawRect(
      bgRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(-.64, -1),
          end: Alignment(.64, 1),
          colors: [Color(0xFF192338), Color(0xFF0C1322), Color(0xFF060911)],
          stops: [0, .48, 1],
        ).createShader(bgRect),
    );

    // Sliced celestial monolith (38-degree progressive Swiss cuts).
    const center = Offset(118, 136);
    const radius = 66.0;
    final sphereRect = Rect.fromCircle(center: center, radius: radius);
    canvas.saveLayer(bgRect, Paint());
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(-.72, -.84),
          end: Alignment(.72, .84),
          colors: [Color(0xFFFFFFFF), Color(0xFFD7E8FC), Color(0xFF89B5E8)],
          stops: [0, .52, 1],
        ).createShader(sphereRect),
    );
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(-38 * math.pi / 180);
    final cut = Paint()..blendMode = BlendMode.clear;
    canvas.drawRect(const Rect.fromLTWH(-84, 4, 168, 8), cut);
    canvas.drawRect(const Rect.fromLTWH(-84, 23, 168, 10), cut);
    canvas.drawRect(const Rect.fromLTWH(-84, 45, 168, 12), cut);
    canvas.restore();
    canvas.restore();

    // Warm champagne companion satellite orb with clean breathing clearance.
    const dotCenter = Offset(185, 74);
    canvas.drawCircle(
      dotCenter,
      14.5,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(-.64, -.76),
          end: Alignment(.68, .76),
          colors: [Color(0xFFFFF5E2), Color(0xFFEEBE84)],
        ).createShader(Rect.fromCircle(center: dotCenter, radius: 14.5)),
    );
    canvas.restore();

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(5, 5, 246, 246),
        const Radius.circular(55),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x47FFFFFF), Color(0x18B6D6FF), Color(0x0AFFFFFF)],
          stops: [0, .26, 1],
        ).createShader(bgRect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitalBrandMark old) => false;
}
