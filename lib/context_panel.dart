import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'store.dart';
import 'theme.dart';
import 'forms.dart';

class PartnerContext extends StatelessWidget {
  const PartnerContext(
    this.store,
    this.partner, {
    required this.openMemory,
    required this.openAccess,
    required this.close,
    super.key,
  });
  final Store store;
  final Record partner;
  final VoidCallback openMemory, openAccess, close;
  @override
  Widget build(BuildContext context) {
    final id = partner['id'] as int;
    final model = partner['model_id'] as int?;
    final records = store
        .availableMemories(id)
        .where((m) => m['partner_id'] == id)
        .toList();
    final moments = records
        .where(
          (r) =>
              r['type'] == '关系里程碑' ||
              r['type'] == '共同经历' ||
              r['kind'] == '个人事件',
        )
        .take(3);
    final task = store.tools.runs(partner: id).firstOrNull;
    final summary = personaDescription(persona(partner));
    final scopes = store.tools.enabled
        ? store.tools.resources
                  .where(
                    (r) => store.tools.selectTask(id, r['id'] as int) != null,
                  )
                  .length +
              [Capability.desktop, Capability.browser]
                  .where((c) => store.tools.enabledFor(id, c))
                  .expand(store.tools.scopes)
                  .length
        : 0;
    Widget heading(IconData icon, String name) => Padding(
      padding: const EdgeInsets.only(top: 21, bottom: 10),
      child: Row(
        children: [
          Icon(icon, color: accent, size: 16),
          const SizedBox(width: 8),
          Text(
            name,
            style: const TextStyle(
              color: ink,
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
    Widget line(String text) => Text(
      text,
      style: caption.copyWith(height: 1.75, fontSize: 13),
      maxLines: 5,
      overflow: TextOverflow.ellipsis,
    );
    return GlassSurface(
      child: Material(
        type: MaterialType.transparency,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(19, 15, 19, 24),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '伙伴档案',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: '收起档案',
                  onPressed: close,
                  icon: const Icon(LucideIcons.panelRight, size: 18),
                ),
              ],
            ),
            const Divider(height: 22),
            Row(
              children: [
                PartnerAvatar(store, partner, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        partner['name'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        model == null
                            ? '尚未选择模型'
                            : store.model(model)?['model'] as String? ??
                                  '模型不可用',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            line(summary),
            heading(LucideIcons.orbit, '记忆宇宙'),
            InkWell(
              hoverColor: glassSelected,
              onTap: openMemory,
              borderRadius: BorderRadius.circular(14),
              child: Ink(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: hairlineStrong),
                  gradient: const LinearGradient(
                    colors: [glassComposer, Color(0x38498aea)],
                  ),
                  image: const DecorationImage(
                    image: starfall,
                    fit: BoxFit.cover,
                    alignment: Alignment(.4, -.68),
                    opacity: .55,
                  ),
                ),
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${records.length} 条已确认',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            partner['memory_isolated'] == 1
                                ? '仅当前伙伴'
                                : '伙伴互通已开启',
                            style: caption,
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      LucideIcons.arrowUpRight,
                      size: 16,
                      color: accent,
                    ),
                  ],
                ),
              ),
            ),
            heading(LucideIcons.calendarDays, '重要时刻'),
            if (moments.isEmpty) line('确认的共同经历会出现在这里。'),
            for (final row in moments)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 7, right: 9),
                      child: Icon(
                        LucideIcons.circleDot,
                        size: 10,
                        color: lavender,
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (row['event_day'] != null)
                            Text(
                              row['event_day'] as String,
                              style: caption.copyWith(color: lavender),
                            ),
                          line(row['body'] as String),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            heading(LucideIcons.shieldCheck, '能力与任务'),
            line(
              '${store.tools.mode(id).title} · ${store.tools.enabled ? (scopes == 0 ? "暂无目录、应用或网站授权" : "本轮可选 $scopes 项授权") : "总开关已关闭"}',
            ),
            if (task != null) line('${task["action"]} · ${task["decision"]}'),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: openAccess,
              icon: const Icon(LucideIcons.shieldCheck, size: 16),
              label: const Text('查看伙伴权限'),
            ),
          ],
        ),
      ),
    );
  }
}
