import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// Five curated Bloom & Editorial system palettes (3 light + 2 dark).
enum AppPaletteId {
  daylightBloom,
  warmPaper,
  sakuraIris,
  starlight,
  obsidian,
}

/// Complete semantic color & lighting token set for one system palette.
/// Registered as a [ThemeExtension] so every widget adapts instantaneously
/// with smooth [AnimatedTheme] transitions across light and dark modes.
class CompanionPalette extends ThemeExtension<CompanionPalette> {
  const CompanionPalette({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.tagline,
    required this.brightness,
    required this.useStarfieldByDefault,
    required this.swatchPrimary,
    required this.swatchSecondary,
    required this.canvas,
    required this.ambientOrbA,
    required this.ambientOrbB,
    required this.ambientOrbC,
    required this.islandGlass,
    required this.islandSolid,
    required this.cardGlass,
    required this.modalSurface,
    required this.menuSurface,
    required this.composerGlass,
    required this.bubblePartner,
    required this.bubblePartnerEdge,
    required this.bubbleUserStart,
    required this.bubbleUserEnd,
    required this.bubbleUserInk,
    required this.ink,
    required this.muted,
    required this.subtle,
    required this.roleplayCue,
    required this.accent,
    required this.accentDeep,
    required this.accentBright,
    required this.warmGold,
    required this.lavender,
    required this.danger,
    required this.dangerSolid,
    required this.hairline,
    required this.hairlineStrong,
    required this.whisperRim,
    required this.hoverFill,
    required this.selectedFill,
    required this.pillBg,
    required this.codeBg,
    required this.scrimTop,
    required this.spotlightGlow,
    required this.shadowColor,
  });

  final AppPaletteId id;
  final String label;
  final String shortLabel;
  final String tagline;
  final Brightness brightness;
  final bool useStarfieldByDefault;
  final Color swatchPrimary;
  final Color swatchSecondary;

  final Color canvas;
  final Color ambientOrbA;
  final Color ambientOrbB;
  final Color ambientOrbC;

  final Color islandGlass;
  final Color islandSolid;
  final Color cardGlass;
  final Color modalSurface;
  final Color menuSurface;
  final Color composerGlass;

  final Color bubblePartner;
  final Color bubblePartnerEdge;
  final Color bubbleUserStart;
  final Color bubbleUserEnd;
  final Color bubbleUserInk;

  final Color ink;
  final Color muted;
  final Color subtle;
  final Color roleplayCue;

  final Color accent;
  final Color accentDeep;
  final Color accentBright;
  final Color warmGold;
  final Color lavender;
  final Color danger;
  final Color dangerSolid;

  final Color hairline;
  final Color hairlineStrong;
  final Color whisperRim;
  final Color hoverFill;
  final Color selectedFill;
  final Color pillBg;
  final Color codeBg;
  final Color scrimTop;
  final Color spotlightGlow;
  final Color shadowColor;

  bool get isDark => brightness == Brightness.dark;

  List<BoxShadow> get islandShadows => isDark
      ? [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.42),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ]
      : [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.07),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ];

  List<BoxShadow> get bubbleShadows => isDark
      ? [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.28),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ]
      : [
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.055),
            blurRadius: 18,
            offset: const Offset(0, 5),
          ),
          BoxShadow(
            color: shadowColor.withValues(alpha: 0.025),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ];

  static CompanionPalette of(BuildContext context) =>
      Theme.of(context).extension<CompanionPalette>() ?? starlight;

  static CompanionPalette byId(AppPaletteId id) => switch (id) {
    AppPaletteId.daylightBloom => daylightBloom,
    AppPaletteId.warmPaper => warmPaper,
    AppPaletteId.sakuraIris => sakuraIris,
    AppPaletteId.starlight => starlight,
    AppPaletteId.obsidian => obsidian,
  };

  static const List<CompanionPalette> all = [
    starlight,
    daylightBloom,
    warmPaper,
    sakuraIris,
    obsidian,
  ];

  /// 1. 星夜流光 · Luminous Liquid-Glass over Starfall Sky (Default Dark)
  static const starlight = CompanionPalette(
    id: AppPaletteId.starlight,
    label: '星夜流光',
    shortLabel: '星夜',
    tagline: '动态星空 × 液态通透琉璃',
    brightness: Brightness.dark,
    useStarfieldByDefault: true,
    swatchPrimary: Color(0xFF4CAEFF),
    swatchSecondary: Color(0xFF0A1936),
    canvas: Color(0xFF040B18),
    ambientOrbA: Color(0xFF2874E0),
    ambientOrbB: Color(0xFF6B5CE7),
    ambientOrbC: Color(0xFF2DC7D6),
    islandGlass: Color(0x96071122),
    islandSolid: Color(0xE80A1830),
    cardGlass: Color(0x8009172D),
    modalSurface: Color(0xF00B182E),
    menuSurface: Color(0xF40C1B34),
    composerGlass: Color(0xA6081428),
    bubblePartner: Color(0x9E081529),
    bubblePartnerEdge: Color(0x20D6EBFF),
    bubbleUserStart: Color(0xFF2F7CEB),
    bubbleUserEnd: Color(0xFF5468F2),
    bubbleUserInk: Color(0xFFF8FCFF),
    ink: Color(0xFFF3F8FF),
    muted: Color(0xFF9EB4D1),
    subtle: Color(0xFF7087A8),
    roleplayCue: Color(0xFFB5CAE6),
    accent: Color(0xFF8CD8FF),
    accentDeep: Color(0xFF2B7CE8),
    accentBright: Color(0xFF55C2FF),
    warmGold: Color(0xFFFFD39C),
    lavender: Color(0xFFC8C2FF),
    danger: Color(0xFFFF8DA1),
    dangerSolid: Color(0xFFD64566),
    hairline: Color(0x1FE0F0FF),
    hairlineStrong: Color(0x3AC8E6FF),
    whisperRim: Color(0x20E4F2FF),
    hoverFill: Color(0x1AB8E2FF),
    selectedFill: Color(0x2B6AC2FF),
    pillBg: Color(0x1A8CD8FF),
    codeBg: Color(0xB0040E20),
    scrimTop: Color(0x9A040B18),
    spotlightGlow: Color(0x268CD8FF),
    shadowColor: Color(0xFF010612),
  );

  /// 2. 晨光素白 · Airy Morning-Mist Starlight & Soft Bloom Porcelain
  static const daylightBloom = CompanionPalette(
    id: AppPaletteId.daylightBloom,
    label: '晨光素白',
    shortLabel: '晨光',
    tagline: '晨雾星空 × 柔光冰瓷',
    brightness: Brightness.light,
    useStarfieldByDefault: true,
    swatchPrimary: Color(0xFFF3F7FD),
    swatchSecondary: Color(0xFF6B98F6),
    canvas: Color(0xFFF3F6FC),
    ambientOrbA: Color(0xFFCDE6FF),
    ambientOrbB: Color(0xFFE8DFFF),
    ambientOrbC: Color(0xFFFFE5DD),
    islandGlass: Color(0xBCFFFFFF),
    islandSolid: Color(0xF6FFFFFF),
    cardGlass: Color(0xCCFFFFFF),
    modalSurface: Color(0xFAFFFFFF),
    menuSurface: Color(0xF6FFFFFF),
    composerGlass: Color(0xD6FFFFFF),
    bubblePartner: Color(0xD8FFFFFF),
    bubblePartnerEdge: Color(0x16FFFFFF),
    bubbleUserStart: Color(0xFF5D8EF4),
    bubbleUserEnd: Color(0xFF7B9AF6),
    bubbleUserInk: Color(0xFFFFFFFF),
    ink: Color(0xFF1D2433),
    muted: Color(0xFF636F87),
    subtle: Color(0xFF8F9BB3),
    roleplayCue: Color(0xFF6C7A96),
    accent: Color(0xFF4A7CF0),
    accentDeep: Color(0xFF3967D6),
    accentBright: Color(0xFF6E9CF8),
    warmGold: Color(0xFFD4822A),
    lavender: Color(0xFF8467E8),
    danger: Color(0xFFE05270),
    dangerSolid: Color(0xFFE05270),
    hairline: Color(0x120F172A),
    hairlineStrong: Color(0x200F172A),
    whisperRim: Color(0x55FFFFFF),
    hoverFill: Color(0x0C1E293B),
    selectedFill: Color(0x164A7CF0),
    pillBg: Color(0x124A7CF0),
    codeBg: Color(0xFFEBF1FA),
    scrimTop: Color(0x88F4F7FC),
    spotlightGlow: Color(0x226E9CF8),
    shadowColor: Color(0xFF1A2540),
  );

  /// 3. 暖雾拿铁 · Sunset-Mist Starlight & Warm Cream Paper
  static const warmPaper = CompanionPalette(
    id: AppPaletteId.warmPaper,
    label: '暖雾拿铁',
    shortLabel: '拿铁',
    tagline: '晚霞星空 × 温润奶白',
    brightness: Brightness.light,
    useStarfieldByDefault: true,
    swatchPrimary: Color(0xFFF6EFE6),
    swatchSecondary: Color(0xFFD17D56),
    canvas: Color(0xFFF5EFE7),
    ambientOrbA: Color(0xFFF6DEC8),
    ambientOrbB: Color(0xFFE7EFE8),
    ambientOrbC: Color(0xFFF6E2D5),
    islandGlass: Color(0xBCFFFDF9),
    islandSolid: Color(0xF6FFFDF9),
    cardGlass: Color(0xCCFFFDF9),
    modalSurface: Color(0xFAFFFDF9),
    menuSurface: Color(0xF6FFFDF9),
    composerGlass: Color(0xD8FFFDF9),
    bubblePartner: Color(0xDAFFFDF9),
    bubblePartnerEdge: Color(0x1838271A),
    bubbleUserStart: Color(0xFFCC7853),
    bubbleUserEnd: Color(0xFFDC916C),
    bubbleUserInk: Color(0xFFFFFDF9),
    ink: Color(0xFF282019),
    muted: Color(0xFF726356),
    subtle: Color(0xFF9E8F81),
    roleplayCue: Color(0xFF817061),
    accent: Color(0xFFC06740),
    accentDeep: Color(0xFFA85531),
    accentBright: Color(0xFFDC855D),
    warmGold: Color(0xFFB87018),
    lavender: Color(0xFF936A8C),
    danger: Color(0xFFCE4E5D),
    dangerSolid: Color(0xFFCE4E5D),
    hairline: Color(0x1438271A),
    hairlineStrong: Color(0x2238271A),
    whisperRim: Color(0x55FFFDF9),
    hoverFill: Color(0x0B38271A),
    selectedFill: Color(0x16C86D46),
    pillBg: Color(0x12C86D46),
    codeBg: Color(0xFFEFE6DC),
    scrimTop: Color(0x88F5EFE7),
    spotlightGlow: Color(0x20DC855D),
    shadowColor: Color(0xFF332316),
  );

  /// 4. 樱雾琉璃 · Sakura-Aurora Starlight & Soft Iris Bloom
  static const sakuraIris = CompanionPalette(
    id: AppPaletteId.sakuraIris,
    label: '樱雾琉璃',
    shortLabel: '樱雾',
    tagline: '樱色星海 × 灵动粉紫',
    brightness: Brightness.light,
    useStarfieldByDefault: true,
    swatchPrimary: Color(0xFFFBE9F4),
    swatchSecondary: Color(0xFFA276F4),
    canvas: Color(0xFFF9F4FB),
    ambientOrbA: Color(0xFFFFD8EC),
    ambientOrbB: Color(0xFFE2D8FF),
    ambientOrbC: Color(0xFFD6F1FF),
    islandGlass: Color(0xBAFFFFFF),
    islandSolid: Color(0xF6FFFFFF),
    cardGlass: Color(0xCCFFFFFF),
    modalSurface: Color(0xFAFFFCFF),
    menuSurface: Color(0xF6FFFFFF),
    composerGlass: Color(0xD6FFFFFF),
    bubblePartner: Color(0xD8FFFFFF),
    bubblePartnerEdge: Color(0x186B3FA0),
    bubbleUserStart: Color(0xFF9776F4),
    bubbleUserEnd: Color(0xFFD978B8),
    bubbleUserInk: Color(0xFFFFFFFF),
    ink: Color(0xFF271E36),
    muted: Color(0xFF6E6186),
    subtle: Color(0xFF9C8EB3),
    roleplayCue: Color(0xFF7D6D98),
    accent: Color(0xFF845EF2),
    accentDeep: Color(0xFF6F47E0),
    accentBright: Color(0xFFB085FA),
    warmGold: Color(0xFFD4822A),
    lavender: Color(0xFF9B68EE),
    danger: Color(0xFFDD4B7F),
    dangerSolid: Color(0xFFDD4B7F),
    hairline: Color(0x144C2A78),
    hairlineStrong: Color(0x224C2A78),
    whisperRim: Color(0x58FFFFFF),
    hoverFill: Color(0x0C7C4DFF),
    selectedFill: Color(0x16845EF2),
    pillBg: Color(0x12845EF2),
    codeBg: Color(0xFFF2EAF9),
    scrimTop: Color(0x88F9F4FB),
    spotlightGlow: Color(0x22B085FA),
    shadowColor: Color(0xFF2D1B4D),
  );

  /// 5. 暗曜极简 · Smoked Midnight Starlight (Linear / Raycast Minimal Dark)
  static const obsidian = CompanionPalette(
    id: AppPaletteId.obsidian,
    label: '暗曜极简',
    shortLabel: '暗曜',
    tagline: '静谧银灰夜空 × 曜石琉璃',
    brightness: Brightness.dark,
    useStarfieldByDefault: true,
    swatchPrimary: Color(0xFF181B24),
    swatchSecondary: Color(0xFF8FA4FF),
    canvas: Color(0xFF0C0E13),
    ambientOrbA: Color(0xFF252D48),
    ambientOrbB: Color(0xFF2D2245),
    ambientOrbC: Color(0xFF17353B),
    islandGlass: Color(0xA6131620),
    islandSolid: Color(0xF0151822),
    cardGlass: Color(0xB4171B26),
    modalSurface: Color(0xF2151923),
    menuSurface: Color(0xF41A1E2A),
    composerGlass: Color(0xBC151923),
    bubblePartner: Color(0xBA161A25),
    bubblePartnerEdge: Color(0x1AFFFFFF),
    bubbleUserStart: Color(0xFF5D6FF0),
    bubbleUserEnd: Color(0xFF7B68F2),
    bubbleUserInk: Color(0xFFF9FAFF),
    ink: Color(0xFFF3F5FA),
    muted: Color(0xFF9AA3B5),
    subtle: Color(0xFF697285),
    roleplayCue: Color(0xFFB4BCD0),
    accent: Color(0xFF96AAFF),
    accentDeep: Color(0xFF5D6FF0),
    accentBright: Color(0xFFAEBEFF),
    warmGold: Color(0xFFF2C988),
    lavender: Color(0xFFC4B5FD),
    danger: Color(0xFFFF7E96),
    dangerSolid: Color(0xFFE05270),
    hairline: Color(0x16FFFFFF),
    hairlineStrong: Color(0x28FFFFFF),
    whisperRim: Color(0x1AFFFFFF),
    hoverFill: Color(0x12FFFFFF),
    selectedFill: Color(0x228FA4FF),
    pillBg: Color(0x188FA4FF),
    codeBg: Color(0xFF0E1118),
    scrimTop: Color(0x880C0E13),
    spotlightGlow: Color(0x228FA4FF),
    shadowColor: Color(0xFF000000),
  );

  @override
  CompanionPalette copyWith({
    AppPaletteId? id,
    String? label,
    String? shortLabel,
    String? tagline,
    Brightness? brightness,
    bool? useStarfieldByDefault,
    Color? swatchPrimary,
    Color? swatchSecondary,
    Color? canvas,
    Color? ambientOrbA,
    Color? ambientOrbB,
    Color? ambientOrbC,
    Color? islandGlass,
    Color? islandSolid,
    Color? cardGlass,
    Color? modalSurface,
    Color? menuSurface,
    Color? composerGlass,
    Color? bubblePartner,
    Color? bubblePartnerEdge,
    Color? bubbleUserStart,
    Color? bubbleUserEnd,
    Color? bubbleUserInk,
    Color? ink,
    Color? muted,
    Color? subtle,
    Color? roleplayCue,
    Color? accent,
    Color? accentDeep,
    Color? accentBright,
    Color? warmGold,
    Color? lavender,
    Color? danger,
    Color? dangerSolid,
    Color? hairline,
    Color? hairlineStrong,
    Color? whisperRim,
    Color? hoverFill,
    Color? selectedFill,
    Color? pillBg,
    Color? codeBg,
    Color? scrimTop,
    Color? spotlightGlow,
    Color? shadowColor,
  }) => CompanionPalette(
    id: id ?? this.id,
    label: label ?? this.label,
    shortLabel: shortLabel ?? this.shortLabel,
    tagline: tagline ?? this.tagline,
    brightness: brightness ?? this.brightness,
    useStarfieldByDefault: useStarfieldByDefault ?? this.useStarfieldByDefault,
    swatchPrimary: swatchPrimary ?? this.swatchPrimary,
    swatchSecondary: swatchSecondary ?? this.swatchSecondary,
    canvas: canvas ?? this.canvas,
    ambientOrbA: ambientOrbA ?? this.ambientOrbA,
    ambientOrbB: ambientOrbB ?? this.ambientOrbB,
    ambientOrbC: ambientOrbC ?? this.ambientOrbC,
    islandGlass: islandGlass ?? this.islandGlass,
    islandSolid: islandSolid ?? this.islandSolid,
    cardGlass: cardGlass ?? this.cardGlass,
    modalSurface: modalSurface ?? this.modalSurface,
    menuSurface: menuSurface ?? this.menuSurface,
    composerGlass: composerGlass ?? this.composerGlass,
    bubblePartner: bubblePartner ?? this.bubblePartner,
    bubblePartnerEdge: bubblePartnerEdge ?? this.bubblePartnerEdge,
    bubbleUserStart: bubbleUserStart ?? this.bubbleUserStart,
    bubbleUserEnd: bubbleUserEnd ?? this.bubbleUserEnd,
    bubbleUserInk: bubbleUserInk ?? this.bubbleUserInk,
    ink: ink ?? this.ink,
    muted: muted ?? this.muted,
    subtle: subtle ?? this.subtle,
    roleplayCue: roleplayCue ?? this.roleplayCue,
    accent: accent ?? this.accent,
    accentDeep: accentDeep ?? this.accentDeep,
    accentBright: accentBright ?? this.accentBright,
    warmGold: warmGold ?? this.warmGold,
    lavender: lavender ?? this.lavender,
    danger: danger ?? this.danger,
    dangerSolid: dangerSolid ?? this.dangerSolid,
    hairline: hairline ?? this.hairline,
    hairlineStrong: hairlineStrong ?? this.hairlineStrong,
    whisperRim: whisperRim ?? this.whisperRim,
    hoverFill: hoverFill ?? this.hoverFill,
    selectedFill: selectedFill ?? this.selectedFill,
    pillBg: pillBg ?? this.pillBg,
    codeBg: codeBg ?? this.codeBg,
    scrimTop: scrimTop ?? this.scrimTop,
    spotlightGlow: spotlightGlow ?? this.spotlightGlow,
    shadowColor: shadowColor ?? this.shadowColor,
  );

  @override
  CompanionPalette lerp(ThemeExtension<CompanionPalette>? other, double t) {
    if (other is! CompanionPalette) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t) ?? b;
    return CompanionPalette(
      id: t < 0.5 ? id : other.id,
      label: t < 0.5 ? label : other.label,
      shortLabel: t < 0.5 ? shortLabel : other.shortLabel,
      tagline: t < 0.5 ? tagline : other.tagline,
      brightness: t < 0.5 ? brightness : other.brightness,
      useStarfieldByDefault:
          t < 0.5 ? useStarfieldByDefault : other.useStarfieldByDefault,
      swatchPrimary: l(swatchPrimary, other.swatchPrimary),
      swatchSecondary: l(swatchSecondary, other.swatchSecondary),
      canvas: l(canvas, other.canvas),
      ambientOrbA: l(ambientOrbA, other.ambientOrbA),
      ambientOrbB: l(ambientOrbB, other.ambientOrbB),
      ambientOrbC: l(ambientOrbC, other.ambientOrbC),
      islandGlass: l(islandGlass, other.islandGlass),
      islandSolid: l(islandSolid, other.islandSolid),
      cardGlass: l(cardGlass, other.cardGlass),
      modalSurface: l(modalSurface, other.modalSurface),
      menuSurface: l(menuSurface, other.menuSurface),
      composerGlass: l(composerGlass, other.composerGlass),
      bubblePartner: l(bubblePartner, other.bubblePartner),
      bubblePartnerEdge: l(bubblePartnerEdge, other.bubblePartnerEdge),
      bubbleUserStart: l(bubbleUserStart, other.bubbleUserStart),
      bubbleUserEnd: l(bubbleUserEnd, other.bubbleUserEnd),
      bubbleUserInk: l(bubbleUserInk, other.bubbleUserInk),
      ink: l(ink, other.ink),
      muted: l(muted, other.muted),
      subtle: l(subtle, other.subtle),
      roleplayCue: l(roleplayCue, other.roleplayCue),
      accent: l(accent, other.accent),
      accentDeep: l(accentDeep, other.accentDeep),
      accentBright: l(accentBright, other.accentBright),
      warmGold: l(warmGold, other.warmGold),
      lavender: l(lavender, other.lavender),
      danger: l(danger, other.danger),
      dangerSolid: l(dangerSolid, other.dangerSolid),
      hairline: l(hairline, other.hairline),
      hairlineStrong: l(hairlineStrong, other.hairlineStrong),
      whisperRim: l(whisperRim, other.whisperRim),
      hoverFill: l(hoverFill, other.hoverFill),
      selectedFill: l(selectedFill, other.selectedFill),
      pillBg: l(pillBg, other.pillBg),
      codeBg: l(codeBg, other.codeBg),
      scrimTop: l(scrimTop, other.scrimTop),
      spotlightGlow: l(spotlightGlow, other.spotlightGlow),
      shadowColor: l(shadowColor, other.shadowColor),
    );
  }
}

/// Lightweight UI-only theme, wallpaper, FX & companion studio state persisted
/// as `ui_theme.json` inside the app data directory (zero SQLite schema changes).
class ThemeController extends ChangeNotifier {
  ThemeController({
    Directory? storageDirectory,
    AppPaletteId initialPalette = AppPaletteId.starlight,
    bool? initialStarfield,
  }) : _file = storageDirectory == null
           ? null
           : File(p.join(storageDirectory.path, 'ui_theme.json')),
       _paletteId = initialPalette,
       _starfieldOverride = initialStarfield {
    _load();
  }

  final File? _file;
  AppPaletteId _paletteId;
  bool? _starfieldOverride;
  String _wallpaperId = 'starfall';
  String? _customWallpaperPath;
  bool _autoAnimateWallpaper = true;
  String _wallpaperFit = 'cover';
  String _wallpaperMotion = 'breathe';
  double _veilStrength = 0.16;
  Set<String> _enabledFx = {'meteors', 'sparkles'};
  double _fxIntensity = 1.0;
  bool _showDeskPet = true;
  bool _petAutoSpeak = true;
  Map<String, String> _partnerChibis = {};

  AppPaletteId get paletteId => _paletteId;
  CompanionPalette get palette => CompanionPalette.byId(_paletteId);
  bool get showStarfield =>
      _starfieldOverride ?? palette.useStarfieldByDefault;
  String get wallpaperId => _wallpaperId;
  String? get customWallpaperPath => _customWallpaperPath;
  bool get autoAnimateWallpaper => _autoAnimateWallpaper;
  String get wallpaperFit => _wallpaperFit;
  String get wallpaperMotion => _wallpaperMotion;
  double get veilStrength => _veilStrength;
  Set<String> get enabledFx => Set<String>.unmodifiable(_enabledFx);
  double get fxIntensity => _fxIntensity;
  bool get showDeskPet => _showDeskPet;
  bool get petAutoSpeak => _petAutoSpeak;

  String? partnerChibi(int partnerId) => _partnerChibis['$partnerId'];

  void selectPalette(AppPaletteId id) {
    if (_paletteId == id && _starfieldOverride == null) return;
    _paletteId = id;
    _starfieldOverride = null;
    _save();
    notifyListeners();
  }

  void setShowStarfield(bool value) {
    if (showStarfield == value) return;
    _starfieldOverride = value;
    _save();
    notifyListeners();
  }

  void selectWallpaper(String id, {String? customPath}) {
    _wallpaperId = id;
    if (id == 'custom' && customPath != null) {
      _customWallpaperPath = customPath;
    }
    _starfieldOverride = true;
    _save();
    notifyListeners();
  }

  void setAutoAnimateWallpaper(bool value) {
    if (_autoAnimateWallpaper == value) return;
    _autoAnimateWallpaper = value;
    if (!value && _wallpaperMotion != 'off') {
      _wallpaperMotion = 'off';
    } else if (value && _wallpaperMotion == 'off') {
      _wallpaperMotion = 'breathe';
    }
    _save();
    notifyListeners();
  }

  void setWallpaperFit(String value) {
    if (_wallpaperFit == value) return;
    _wallpaperFit = value;
    _save();
    notifyListeners();
  }

  void setWallpaperMotion(String value) {
    if (_wallpaperMotion == value) return;
    _wallpaperMotion = value;
    _autoAnimateWallpaper = value != 'off';
    _save();
    notifyListeners();
  }

  void setVeilStrength(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if ((_veilStrength - clamped).abs() < 0.005) return;
    _veilStrength = clamped;
    _save();
    notifyListeners();
  }

  void toggleFx(String key) {
    final next = Set<String>.from(_enabledFx);
    if (!next.remove(key)) next.add(key);
    _enabledFx = next;
    _save();
    notifyListeners();
  }

  void clearFx() {
    if (_enabledFx.isEmpty) return;
    _enabledFx = {};
    _save();
    notifyListeners();
  }

  void setFxIntensity(double value) {
    final clamped = value.clamp(0.3, 1.8);
    if ((_fxIntensity - clamped).abs() < 0.01) return;
    _fxIntensity = clamped;
    _save();
    notifyListeners();
  }

  void setShowDeskPet(bool value) {
    if (_showDeskPet == value) return;
    _showDeskPet = value;
    _save();
    notifyListeners();
  }

  void setPetAutoSpeak(bool value) {
    if (_petAutoSpeak == value) return;
    _petAutoSpeak = value;
    _save();
    notifyListeners();
  }

  void setPartnerChibi(int partnerId, String? value) {
    final next = Map<String, String>.from(_partnerChibis);
    if (value == null || value.isEmpty) {
      next.remove('$partnerId');
    } else {
      next['$partnerId'] = value;
    }
    _partnerChibis = next;
    _save();
    notifyListeners();
  }

  void _load() {
    final file = _file;
    if (file == null || !file.existsSync()) return;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! Map) return;
      final name = raw['palette'] as String?;
      if (name != null) {
        for (final id in AppPaletteId.values) {
          if (id.name == name) {
            _paletteId = id;
            break;
          }
        }
      }
      if (raw['starfield'] is bool) {
        _starfieldOverride = raw['starfield'] as bool;
      }
      if (raw['wallpaperId'] is String) {
        _wallpaperId = raw['wallpaperId'] as String;
      }
      if (raw['customWallpaperPath'] is String) {
        _customWallpaperPath = raw['customWallpaperPath'] as String;
      }
      if (raw['autoAnimateWallpaper'] is bool) {
        _autoAnimateWallpaper = raw['autoAnimateWallpaper'] as bool;
      }
      if (raw['wallpaperFit'] is String) {
        _wallpaperFit = raw['wallpaperFit'] as String;
      }
      if (raw['wallpaperMotion'] is String) {
        _wallpaperMotion = raw['wallpaperMotion'] as String;
      }
      if (raw['veilStrength'] is num) {
        _veilStrength = (raw['veilStrength'] as num).toDouble().clamp(0.0, 1.0);
      }
      if (raw['enabledFx'] is List) {
        _enabledFx = (raw['enabledFx'] as List).whereType<String>().toSet();
      }
      if (raw['fxIntensity'] is num) {
        _fxIntensity = (raw['fxIntensity'] as num).toDouble().clamp(0.3, 1.8);
      }
      if (raw['showDeskPet'] is bool) {
        _showDeskPet = raw['showDeskPet'] as bool;
      }
      if (raw['petAutoSpeak'] is bool) {
        _petAutoSpeak = raw['petAutoSpeak'] as bool;
      }
      if (raw['partnerChibis'] is Map) {
        _partnerChibis = {
          for (final entry in (raw['partnerChibis'] as Map).entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        };
      }
    } catch (_) {
      // Ignore malformed UI theme file and fall back cleanly.
    }
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({
          'palette': _paletteId.name,
          if (_starfieldOverride != null) 'starfield': _starfieldOverride,
          'wallpaperId': _wallpaperId,
          if (_customWallpaperPath != null)
            'customWallpaperPath': _customWallpaperPath,
          'autoAnimateWallpaper': _autoAnimateWallpaper,
          'wallpaperFit': _wallpaperFit,
          'wallpaperMotion': _wallpaperMotion,
          'veilStrength': _veilStrength,
          'enabledFx': _enabledFx.toList(),
          'fxIntensity': _fxIntensity,
          'showDeskPet': _showDeskPet,
          'petAutoSpeak': _petAutoSpeak,
          if (_partnerChibis.isNotEmpty) 'partnerChibis': _partnerChibis,
        }),
      );
    } catch (_) {
      // Non-fatal UI preference write error.
    }
  }
}

/// Inherited scope exposing [ThemeController] anywhere in the widget tree.
class ThemeScope extends InheritedNotifier<ThemeController> {
  const ThemeScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeScope>()?.notifier;
}
