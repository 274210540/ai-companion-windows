import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'bloom_motion.dart';
import 'contracts/m3_workshop_contract.dart';
import 'stage_panel.dart';
import 'store.dart';
import 'theme.dart';
import 'forms.dart';

class PartnerContext extends StatefulWidget {
  const PartnerContext(
    this.store,
    this.partner, {
    required this.openMemory,
    required this.openAccess,
    required this.close,
    this.editPartner,
    this.openStudio,
    this.stageController,
    super.key,
  });
  final Store store;
  final Record partner;
  final VoidCallback openMemory, openAccess, close;
  final VoidCallback? editPartner, openStudio;
  final M3StageController? stageController;

  @override
  State<PartnerContext> createState() => _PartnerContextState();
}

class _PartnerContextState extends State<PartnerContext> {
  bool _showStage = false;

  Store get store => widget.store;
  Record get partner => widget.partner;
  VoidCallback get openMemory => widget.openMemory;
  VoidCallback get openAccess => widget.openAccess;
  VoidCallback get close => widget.close;
  VoidCallback? get editPartner => widget.editPartner;
  VoidCallback? get openStudio => widget.openStudio;

  @override
  void didUpdateWidget(covariant PartnerContext oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.stageController == null && _showStage) {
      _showStage = false;
    } else if (oldWidget.stageController == null &&
        widget.stageController != null) {
      _showStage = true;
    }
  }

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
    final pal = CompanionPalette.of(context);
    Widget heading(IconData icon, String name) => Padding(
      padding: const EdgeInsets.only(top: 21, bottom: 10),
      child: Row(
        children: [
          Icon(icon, color: pal.accent, size: 16),
          const SizedBox(width: 8),
          Text(
            name,
            style: TextStyle(
              color: pal.ink,
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
    Widget line(String text) => Text(
      text,
      style: captionStyle(context).copyWith(height: 1.75, fontSize: 13),
      maxLines: 5,
      overflow: TextOverflow.ellipsis,
    );
    return GlassSurface(
      radius: 22,
      blur: 24,
      color: pal.islandGlass,
      edge: pal.whisperRim,
      shadows: pal.islandShadows,
      child: Material(
        type: MaterialType.transparency,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _showStage && widget.stageController != null
                        ? '舞台状态'
                        : '伙伴档案',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: pal.muted,
                    ),
                  ),
                ),
                IconButton(
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(28),
                    padding: const EdgeInsets.all(4),
                  ),
                  tooltip: '收起档案',
                  onPressed: close,
                  icon: const Icon(LucideIcons.panelRight, size: 15),
                ),
              ],
            ),
            if (widget.stageController != null) ...[
              const SizedBox(height: 8),
              segmentTrack(
                Row(
                  children: [
                    for (final tab in [
                      (false, '伙伴档案'),
                      (true, '舞台状态'),
                    ])
                      Expanded(
                        child: TextButton(
                          onPressed: () => setState(() => _showStage = tab.$1),
                          style: TextButton.styleFrom(
                            backgroundColor: _showStage == tab.$1
                                ? pal.selectedFill
                                : Colors.transparent,
                            foregroundColor: _showStage == tab.$1
                                ? pal.accent
                                : pal.muted,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(9),
                            ),
                            minimumSize: const Size(0, 30),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          child: Text(
                            tab.$2,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (_showStage && widget.stageController != null) ...[
              RpStagePanel(controller: widget.stageController!),
            ] else ...[
            Tooltip(
              message: editPartner != null ? '点击编辑伙伴档案与人设' : '',
              child: BloomTapScale(
                borderRadius: 16,
                hoverScale: 1.015,
                hoverLiftY: -1.5,
                onTap: editPartner,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: glassCard(
                    color: pal.cardGlass,
                    radius: 16,
                    edge: pal.hairlineStrong,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          BloomFloatBob(
                            amplitude: 1.4,
                            periodSeconds: 4.0,
                            child: PartnerAvatar(store, partner, size: 42),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  partner['name'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: pal.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  model == null
                                      ? '尚未选择模型'
                                      : store.model(model)?['model']
                                                as String? ??
                                            '模型不可用',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: captionStyle(context),
                                ),
                              ],
                            ),
                          ),
                          if (editPartner != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: glassCard(
                                color: pal.pillBg,
                                radius: 99,
                                edge: pal.accent.withValues(alpha: 0.35),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    LucideIcons.pencil,
                                    size: 11,
                                    color: pal.accent,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '编辑',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: pal.accent,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 9),
                      line(summary),
                    ],
                  ),
                ),
              ),
            ),
            if (openStudio != null) ...[
              const SizedBox(height: 8),
              BloomTapScale(
                borderRadius: 12,
                hoverScale: 1.015,
                hoverLiftY: -1,
                onTap: openStudio,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: glassCard(
                    color: pal.pillBg,
                    radius: 12,
                    edge: pal.accent.withValues(alpha: 0.28),
                  ),
                  child: Row(
                    children: [
                      Icon(LucideIcons.sparkles, size: 14, color: pal.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '角色展示室 · 60fps 小人',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: pal.ink,
                          ),
                        ),
                      ),
                      Icon(
                        LucideIcons.chevronRight,
                        size: 14,
                        color: pal.accent,
                      ),
                    ],
                  ),
                ),
              ),
            ],
            heading(LucideIcons.orbit, '记忆宇宙'),
            BloomTapScale(
              borderRadius: 16,
              hoverScale: 1.025,
              hoverLiftY: -2,
              onTap: openMemory,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: pal.isDark
                        ? pal.hairlineStrong
                        : const Color(0x284A7CF0),
                  ),
                  gradient: const LinearGradient(
                    colors: [Color(0xDD08162F), Color(0xAA254D99)],
                  ),
                  image: const DecorationImage(
                    image: starfall,
                    fit: BoxFit.cover,
                    alignment: Alignment(.4, -.68),
                    opacity: .68,
                  ),
                ),
                padding: const EdgeInsets.all(13),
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
                              fontSize: 15,
                              color: Color(0xFFF6FAFF),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            partner['memory_isolated'] == 1
                                ? '仅当前伙伴'
                                : '伙伴互通已开启',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFFD2E4FA),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      LucideIcons.arrowUpRight,
                      size: 15,
                      color: Color(0xFF96DCFF),
                    ),
                  ],
                ),
              ),
            ),
            heading(LucideIcons.calendarDays, '重要时刻'),
            if (moments.isEmpty) line('确认的共同经历会出现在这里。'),
            for (final row in moments)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6, right: 8),
                      child: Icon(
                        LucideIcons.circleDot,
                        size: 9,
                        color: pal.lavender,
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (row['event_day'] != null)
                            Text(
                              row['event_day'] as String,
                              style: captionStyle(
                                context,
                                color: pal.lavender,
                              ),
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
            BloomTapScale(
              borderRadius: 99,
              hoverScale: 1.02,
              hoverLiftY: -1.5,
              spotlight: false,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: pal.pillBg,
                  foregroundColor: pal.accent,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                ),
                onPressed: openAccess,
                icon: const Icon(LucideIcons.shieldCheck, size: 15),
                label: const Text(
                  '查看伙伴权限',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            ],
          ],
        ),
      ),
    );
  }
}
