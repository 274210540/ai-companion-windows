import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'sky_motion.dart';

const canvas = Color(0xff040e23);
const surface = Color(0xff102340);
const rail = Color(0xff09182f);
const ink = Color(0xfff1f8ff);
const muted = Color(0xffafc5df);
const accent = Color(0xff97deff);
const lavender = Color(0xffc7c6ff);
const leaf = Color(0xff193e64);
const border = Color(0xff2a486c);
const starfall = AssetImage('assets/starfall.png');
const panelRadius = 16.0;
const pageGutter = 24.0;
const chatWidth = 824.0;
const bodyText = TextStyle(fontSize: 15, height: 1.55, color: ink);
const caption = TextStyle(fontSize: 12, color: muted);

ThemeData companionTheme() {
  final corners = BorderRadius.circular(12);
  final outline = OutlineInputBorder(
    borderRadius: corners,
    borderSide: const BorderSide(color: border),
  );
  final button = RoundedRectangleBorder(borderRadius: corners);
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
      outline: border,
      error: const Color(0xffffb3be),
      onError: const Color(0xff330b18),
    ),
    scaffoldBackgroundColor: canvas,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
    dividerColor: border,
    focusColor: const Color(0x55a9bcff),
    hoverColor: const Color(0x22a9bcff),
    highlightColor: const Color(0x33a9bcff),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: rail,
      hintStyle: const TextStyle(color: muted, fontSize: 14),
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: const BorderSide(color: accent, width: 1.7),
      ),
    ),
    iconTheme: const IconThemeData(size: 20, color: ink),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        shape: button,
        minimumSize: const Size(38, 38),
        foregroundColor: ink,
        hoverColor: leaf,
        focusColor: const Color(0x5053adef),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: button,
        minimumSize: const Size(0, 38),
        foregroundColor: accent,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 330),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: border),
      ),
      textStyle: const TextStyle(
        color: ink,
        fontSize: 13,
        fontFamily: 'Microsoft YaHei UI',
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 42),
        shape: button,
        backgroundColor: accent,
        disabledBackgroundColor: leaf,
        disabledForegroundColor: muted,
        foregroundColor: canvas,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 40),
        shape: button,
        side: const BorderSide(color: border),
        foregroundColor: accent,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: border),
      ),
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: surface,
      shape: RoundedRectangleBorder(
        borderRadius: corners,
        side: const BorderSide(color: border),
      ),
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
      SizedBox.square(
        dimension: 36,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              bottom: 0,
              child: Icon(LucideIcons.moon, size: 33, color: accent),
            ),
            Positioned(
              right: 0,
              top: 0,
              child: Icon(
                LucideIcons.sparkles,
                size: 17,
                color: Color(0xffffd6a5),
              ),
            ),
          ],
        ),
      ),
      SizedBox(width: 11),
      Text(
        'AI 伴侣',
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: ink,
          letterSpacing: .6,
        ),
      ),
    ],
  );
}
