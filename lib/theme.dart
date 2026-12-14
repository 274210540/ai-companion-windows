import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'sky_motion.dart';

const canvas = Color(0xFF040B18),
    glassRail = Color(0x9E071224),
    glassHeader = Color(0x8C071326),
    glassComposer = Color(0xC209172E);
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
const bodyText = TextStyle(fontSize: 15, height: 1.55, color: ink);
const caption = TextStyle(fontSize: 12, color: muted);
const _white = Color(0xfff8fcff);
const _softShadow = BoxShadow(
  color: Color(0x55020816),
  blurRadius: 18,
  offset: Offset(0, 5),
);
const _menu = Color(0xf00a182e);
const _track = Color(0x88051020);
BoxDecoration glassCard({
  Color color = cardGlass,
  double radius = 14,
  Color edge = hairline,
}) => BoxDecoration(
  color: color,
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: edge),
);
Widget navHighlight(bool selected, Widget child) => Stack(
  alignment: Alignment.centerLeft,
  children: [
    child,
    if (selected)
      IgnorePointer(
        child: Container(
          width: 3,
          height: 18,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(3),
            color: accent,
            boxShadow: const [BoxShadow(color: accentBright, blurRadius: 8)],
          ),
        ),
      ),
  ],
);

Widget segmentTrack(Widget child) => Container(
  decoration: glassCard(color: _track, radius: 11),
  padding: const EdgeInsets.all(3),
  child: child,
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
    this.color = glassRail,
    this.blur = 20,
    this.radius = 0,
    this.edge = hairline,
    this.focus = false,
    this.padding = EdgeInsets.zero,
    super.key,
  });
  final Widget child;
  final Color color, edge;
  final double blur, radius;
  final bool focus;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) {
    final clear =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.sizeOf(context).width < 720;
    final corners = BorderRadius.circular(radius);
    final content = Container(
      padding: padding,
      color: clear ? Color.alphaBlend(color, const Color(0xbe061328)) : color,
      child: child,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: corners,
        boxShadow: focus
            ? const [BoxShadow(color: Color(0x382e9bed), blurRadius: 19)]
            : null,
      ),
      child: ClipRRect(
        borderRadius: corners,
        child: CustomPaint(
          foregroundPainter: _Rim(
            radius,
            focus ? const Color(0xb88cd8ff) : edge,
            focus ? 1.2 : 1,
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
  const _Rim(this.radius, this.edge, this.width);
  final double radius, width;
  final Color edge;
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
          colors: [Color.alphaBlend(const Color(0x1bffffff), edge), edge, edge],
          stops: const [0, .28, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim old) =>
      edge != old.edge || radius != old.radius || width != old.width;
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
      shadowColor: const Color(0x994ab8f5),
      elevation: 3,
      side: const BorderSide(color: Color(0x5ca7dcff), width: 1),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      minimumSize: const Size(0, 40),
    ).copyWith(
      backgroundBuilder: (context, states, child) =>
          states.contains(WidgetState.disabled)
          ? child!
          : DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(99),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: states.contains(WidgetState.pressed)
                      ? const [Color(0xff245dc1), Color(0xff1a60b8)]
                      : _hot(states)
                      ? const [
                          Color(0xff3285ed),
                          Color(0xff2b8bdd),
                          accentBright,
                        ]
                      : const [
                          accentDeep,
                          Color(0xff206dcd),
                          Color(0xff238ad5),
                        ],
                ),
              ),
              child: child,
            ),
    );
ThemeData companionTheme() {
  final corners = BorderRadius.circular(11);
  final outline = OutlineInputBorder(
    borderRadius: corners,
    borderSide: const BorderSide(color: hairline),
  );
  final button = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(10),
  );
  final selected = WidgetStateProperty.resolveWith<Color>(
    (s) => _on(s)
        ? const Color(0x2b74c4ff)
        : _hot(s)
        ? glassHover
        : const Color(0x0fb8deff),
  );
  final segmentEdge = WidgetStateBorderSide.resolveWith(
    (s) => BorderSide(
      color: _on(s) ? const Color(0x589ce0ff) : const Color(0x1ac8e4ff),
    ),
  );
  final label = WidgetStateTextStyle.resolveWith(
    (s) => TextStyle(
      fontFamily: 'Microsoft YaHei UI',
      color: _on(s) ? ink : muted,
      fontSize: 13,
      fontWeight: _on(s) ? FontWeight.w600 : FontWeight.w500,
    ),
  );
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.dark,
      primary: accent,
      onPrimary: canvas,
      secondary: lavender,
      secondaryContainer: leaf,
      onSecondaryContainer: ink,
      surfaceContainerHighest: leaf,
      surfaceContainer: rail,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: muted,
      outline: hairlineStrong,
      error: danger,
      onError: const Color(0xff330b18),
    ),
    scaffoldBackgroundColor: canvas,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    splashFactory: NoSplash.splashFactory,
    dividerColor: hairline,
    dividerTheme: const DividerThemeData(color: hairline, thickness: 1),
    focusColor: const Color(0x485995df),
    hoverColor: glassHover,
    highlightColor: glassSelected,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0x94051122),
      hintStyle: const TextStyle(color: subtle, fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: const BorderSide(color: Color(0xb88cd8ff), width: 1.25),
      ),
    ),
    iconTheme: const IconThemeData(size: 18, color: muted),
    iconButtonTheme: IconButtonThemeData(
      style:
          IconButton.styleFrom(
            shape: button,
            minimumSize: const Size.square(34),
            padding: const EdgeInsets.all(7),
            iconSize: 18,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            focusColor: glassSelected,
          ).copyWith(
            foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled)
                  ? subtle
                  : _on(s)
                  ? accent
                  : _hot(s)
                  ? ink
                  : muted,
            ),
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => _on(s)
                  ? glassSelected
                  : _hot(s)
                  ? glassHover
                  : Colors.transparent,
            ),
            side: WidgetStateProperty.resolveWith(
              (s) => BorderSide(
                color: _on(s)
                    ? const Color(0x458cd8ff)
                    : _hot(s)
                    ? const Color(0x24cce8ff)
                    : Colors.transparent,
              ),
            ),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: button,
        minimumSize: const Size(0, 34),
        foregroundColor: accent,
        overlayColor: muted,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 330),
      decoration: glassCard(
        color: _menu,
        radius: 8,
        edge: hairlineStrong,
      ).copyWith(boxShadow: const [_softShadow]),
      textStyle: const TextStyle(
        color: ink,
        fontSize: 13,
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
            disabledForegroundColor: const Color(0x66b8cfe8),
            side: const BorderSide(color: Color(0x40cbebff)),
            shadowColor: const Color(0x804ab8f5),
          ).copyWith(
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled)
                  ? const Color(0x1a8ab4dc)
                  : s.contains(WidgetState.pressed)
                  ? const Color(0xff2468c9)
                  : _hot(s)
                  ? const Color(0xff337ce2)
                  : const Color(0xff2469cf),
            ),
            elevation: WidgetStateProperty.resolveWith((s) => _hot(s) ? 6 : 0),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size(0, 36),
            shape: button,
            foregroundColor: ink,
            iconColor: accent,
            textStyle: const TextStyle(
              fontFamily: 'Microsoft YaHei UI',
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
          ).copyWith(
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.pressed)
                  ? const Color(0x30b8deff)
                  : _hot(s)
                  ? const Color(0x26b8deff)
                  : const Color(0x16b8deff),
            ),
            side: WidgetStateProperty.resolveWith(
              (s) => BorderSide(
                color: _hot(s)
                    ? const Color(0x529ce0ff)
                    : const Color(0x2ccce8ff),
              ),
            ),
          ),
    ),
    chipTheme: ChipThemeData(
      color: selected,
      side: segmentEdge,
      labelStyle: label.resolve({}),
      secondaryLabelStyle: label.resolve({WidgetState.selected}),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      checkmarkColor: accent,
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(button),
        side: segmentEdge,
        backgroundColor: selected,
        textStyle: label,
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => _on(s) ? ink : muted,
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 33)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    switchTheme: SwitchThemeData(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? Colors.transparent : hairlineStrong,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? const Color(0xff3388ec) : _track,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? _white : muted,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: const BorderSide(color: hairlineStrong, width: 1.2),
      checkColor: const WidgetStatePropertyAll(_white),
      fillColor: WidgetStateProperty.resolveWith(
        (s) => _on(s) ? const Color(0xff3388ec) : _track,
      ),
    ),
    dialogTheme: DialogThemeData(
      barrierColor: const Color(0xab020815),
      backgroundColor: const Color(0xee0a172c),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: hairlineStrong),
      ),
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: _menu,
      elevation: 12,
      shadowColor: const Color(0x80020816),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: hairlineStrong),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: _menu,
      contentTextStyle: const TextStyle(color: ink),
      behavior: SnackBarBehavior.floating,
      shape: button.copyWith(side: const BorderSide(color: hairlineStrong)),
    ),
  );
}

class NightSky extends StatelessWidget {
  const NightSky({super.key, required this.child, this.chat = false});
  final Widget child;
  final bool chat;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned.fill(
        left: -15,
        right: -15,
        top: -8,
        bottom: -8,
        child: SkyDrift(
          chat: chat,
          child: SkyBackdrop(chat: chat),
        ),
      ),
      child,
    ],
  );
}

class SkyBackdrop extends StatelessWidget {
  const SkyBackdrop({super.key, this.universe = false, this.chat = false});
  final bool universe, chat;

  @override
  Widget build(BuildContext context) {
    final alignment = universe
        ? const Alignment(.35, .25)
        : const Alignment(.32, .15);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: universe ? const Color(0xff081025) : null,
                image: DecorationImage(
                  image: starfall,
                  fit: BoxFit.cover,
                  alignment: alignment,
                  opacity: universe ? .78 : (chat ? .83 : 1),
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: universe
                      ? null
                      : chat
                      ? const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x8f02122a),
                            Color(0x4902122a),
                            Color(0x2502122a),
                            Color(0xaa02122a),
                          ],
                          stops: [0, .48, .74, 1],
                        )
                      : const LinearGradient(
                          colors: [
                            Color(0x9c020f26),
                            Color(0x70021028),
                            Color(0x00061124),
                          ],
                          stops: [0, .35, .76],
                        ),
                ),
              ),
            ),
          ),
          SkyLights(dim: chat, galaxy: !universe, alignment: alignment),
        ],
      ),
    );
  }
}

class CompanionBrand extends StatelessWidget {
  const CompanionBrand({super.key});
  @override
  Widget build(BuildContext context) => const Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      CustomPaint(size: Size.square(36), painter: _MoonMark()),
      SizedBox(width: 11),
      Text(
        'AI 伴侣',
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: ink,
          letterSpacing: .8,
        ),
      ),
    ],
  );
}

class _MoonMark extends CustomPainter {
  const _MoonMark();
  @override
  void paint(Canvas canvas, Size size) {
    const disc = Rect.fromLTWH(1, 5, 29, 29);
    final crescent = Path.combine(
      PathOperation.difference,
      Path()..addOval(disc),
      Path()..addOval(disc.shift(const Offset(9, -5))),
    );
    canvas.drawShadow(crescent, accentBright, 5, true);
    canvas.drawPath(crescent, Paint()..shader = moonRing.createShader(disc));
    for (final (x, y, r) in [
      (25.0, 10.0, 6.6),
      (32.0, 3.0, 2.7),
      (32.0, 18.0, 2.4),
    ]) {
      final star = Path()
        ..moveTo(x, y - r)
        ..quadraticBezierTo(x, y, x + r, y)
        ..quadraticBezierTo(x, y, x, y + r)
        ..quadraticBezierTo(x, y, x - r, y)
        ..quadraticBezierTo(x, y, x, y - r);
      canvas.drawPath(star, Paint()..color = warmGold);
    }
  }

  @override
  bool shouldRepaint(_MoonMark old) => false;
}
