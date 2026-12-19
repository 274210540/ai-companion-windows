import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m1_chat_contract.dart';
import 'theme.dart';

/// Standalone Starlight-glass panel for M1 (`v0.8.8`) lightweight appearance
/// preferences.
///
/// Decoupled via [M1AppearanceRepository] so UI and backend evolve in parallel.
/// Never renders an empty/disabled native caption toggle when
/// [M1AppearanceRepository.supportsNativeCaptionTint] is `false`.
class AppearancePanel extends StatefulWidget {
  const AppearancePanel({super.key, required this.repository, this.onChanged});

  final M1AppearanceRepository repository;
  final ValueChanged<AppearancePrefs>? onChanged;

  @override
  State<AppearancePanel> createState() => _AppearancePanelState();
}

class _AppearancePanelState extends State<AppearancePanel> {
  late AppearancePrefs _prefs;

  @override
  void initState() {
    super.initState();
    _prefs = widget.repository.loadAppearance();
  }

  void _apply(AppearancePrefs next) {
    setState(() => _prefs = next);
    widget.repository.saveAppearance(next);
    widget.onChanged?.call(next);
  }

  void _reset() {
    final defaults = widget.repository.resetAppearance();
    setState(() => _prefs = defaults);
    widget.onChanged?.call(defaults);
  }

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final isDefault = _prefs == AppearancePrefs.defaults;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PreviewRibbon(prefs: _prefs),
        const SizedBox(height: 14),
        GlassSurface(
          radius: 18,
          color: pal.islandGlass,
          edge: pal.whisperRim,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.droplets, size: 16, color: pal.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '气泡通透度',
                      style: TextStyle(
                        color: pal.ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${_prefs.bubbleOpacityPercent}%',
                    style: TextStyle(
                      color: pal.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '调节伙伴气泡底色不透明度，在星空通透感与文字可读性之间自由平衡。',
                style: captionStyle(context),
              ),
              Slider(
                value: _prefs.bubbleOpacityPercent.toDouble(),
                min: AppearancePrefs.minBubbleOpacity.toDouble(),
                max: AppearancePrefs.maxBubbleOpacity.toDouble(),
                divisions: 35,
                label: '${_prefs.bubbleOpacityPercent}%',
                onChanged: (v) =>
                    _apply(_prefs.copyWith(bubbleOpacityPercent: v.round())),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(LucideIcons.type, size: 16, color: pal.accent),
                  SizedBox(width: 8),
                  Text(
                    '消息字号档位',
                    style: TextStyle(
                      color: pal.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final scale in AppearancePrefs.allowedFontScales)
                    ChoiceChip(
                      label: Text('$scale%'),
                      selected: _prefs.fontScalePercent == scale,
                      onSelected: (_) =>
                          _apply(_prefs.copyWith(fontScalePercent: scale)),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              _ToggleRow(
                icon: LucideIcons.feather,
                title: '括号角色动作斜体排版',
                subtitle: '将中文全角括号内的动作描写（如「（把灯芯挑亮了些）」）以暖银斜体柔化呈现。',
                value: _prefs.roleplayItalic,
                onChanged: (v) => _apply(_prefs.copyWith(roleplayItalic: v)),
              ),
              if (widget.repository.supportsNativeCaptionTint) ...[
                const SizedBox(height: 12),
                _ToggleRow(
                  icon: LucideIcons.panelTop,
                  title: '深空原生标题栏着色',
                  subtitle: '仅在支持的 Windows 11 非高对比度模式下启用，让窗口顶栏融入星夜色调。',
                  value: _prefs.nativeCaptionTint,
                  onChanged: (v) =>
                      _apply(_prefs.copyWith(nativeCaptionTint: v)),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: isDefault ? null : _reset,
            icon: const Icon(LucideIcons.rotateCcw, size: 15),
            label: const Text('恢复默认外观'),
          ),
        ),
      ],
    );
  }
}

class _PreviewRibbon extends StatelessWidget {
  const _PreviewRibbon({required this.prefs});

  final AppearancePrefs prefs;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final alpha = (prefs.bubbleOpacityPercent / 100.0).clamp(0.6, 0.95);
    final baseSize = 14.5 * (prefs.fontScalePercent / 100.0);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pal.bubblePartner.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: pal.whisperRim),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('实时预览', style: captionStyle(context)),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              style: TextStyle(
                color: pal.ink,
                fontSize: baseSize,
                height: 1.62,
              ),
              children: [
                TextSpan(
                  text: '（抬头望向星空，声音轻下来）',
                  style: prefs.roleplayItalic
                      ? TextStyle(
                          color: pal.roleplayCue,
                          fontStyle: FontStyle.italic,
                          fontSize: baseSize * 0.97,
                        )
                      : null,
                ),
                const TextSpan(text: ' 今晚的星光刚刚好，坐过来些吧。'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Icon(icon, size: 16, color: CompanionPalette.of(context).accent),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                color: CompanionPalette.of(context).ink,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(subtitle, style: captionStyle(context)),
          ],
        ),
      ),
      const SizedBox(width: 10),
      Switch(value: value, onChanged: onChanged),
    ],
  );
}
