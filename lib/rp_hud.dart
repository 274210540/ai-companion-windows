import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m3_workshop_contract.dart';
import 'theme.dart';

/// Pure Flutter native Starlight-glass HUD card for M3-2B (`v0.10.0`).
///
/// Renders only declarative [RpHudMetric] entries (status bars, badges, items)
/// with zero HTML/JS/WebView execution and full reduced-motion compliance.
class RpStarlightHud extends StatelessWidget {
  const RpStarlightHud({
    super.key,
    required this.metrics,
    this.title = '舞台变量状态',
  });

  final List<RpHudMetric> metrics;
  final String title;

  @override
  Widget build(BuildContext context) {
    final bars = metrics.where((m) => m.kind == RpHudMetricKind.bar).toList();
    final badges = metrics
        .where((m) => m.kind == RpHudMetricKind.badge)
        .toList();
    final items = metrics.where((m) => m.kind == RpHudMetricKind.item).toList();

    return GlassSurface(
      radius: 16,
      color: const Color(0x96071326),
      edge: whisperRim,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.sparkles, size: 15, color: accent),
              const SizedBox(width: 7),
              Text(
                title,
                style: const TextStyle(
                  color: ink,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              const Text('原生安全 HUD', style: caption),
            ],
          ),
          if (metrics.isEmpty) ...[
            const SizedBox(height: 8),
            const Text('当前剧本尚未定义变量指标。', style: caption),
          ],
          if (bars.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final bar in bars) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      bar.label,
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
                  Text(
                    bar.displayValue,
                    style: const TextStyle(
                      color: ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  minHeight: 6,
                  value: (bar.ratio ?? 0).clamp(0.0, 1.0),
                  backgroundColor: const Color(0x336DA8E6),
                  valueColor: const AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
          if (badges.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final badge in badges)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x2458B8FF),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: whisperRim),
                    ),
                    child: Text(
                      '${badge.label} · ${badge.displayValue}',
                      style: const TextStyle(
                        color: ink,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (items.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('持有物品 / 线索', style: caption),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in items)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x880B1A33),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: whisperRim),
                    ),
                    child: Text(
                      '${item.label}${item.displayValue.isEmpty ? "" : " ×${item.displayValue}"}',
                      style: const TextStyle(color: ink, fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
