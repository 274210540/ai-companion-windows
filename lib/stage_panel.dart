import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m3_workshop_contract.dart';
import 'rp_hud.dart';
import 'theme.dart';

/// Right-drawer `舞台状态` panel for script-bound sessions (`v0.10.0`).
///
/// Hosts 3 clean sub-views inside the single unified right drawer:
/// 1. 绑定与 HUD (hard-locked tool isolation badge + pin mode + native HUD)
/// 2. 变量回滚 (checkpoint rollback that NEVER deletes chat or reality memories)
/// 3. 请求透视 (redacted prompt breakdown + Worldbook hit/miss diagnostics)
class RpStagePanel extends StatefulWidget {
  const RpStagePanel({super.key, required this.controller});

  final M3StageController controller;

  @override
  State<RpStagePanel> createState() => _RpStagePanelState();
}

class _RpStagePanelState extends State<RpStagePanel> {
  int _tab = 0;
  bool _busy = false;
  String? _notice;

  Future<void> _run(Future<void> Function() action, String okText) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action();
      if (mounted) setState(() => _notice = okText);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final binding = widget.controller.binding();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _TabPill(
              label: '绑定与 HUD',
              selected: _tab == 0,
              onTap: () => setState(() => _tab = 0),
            ),
            _TabPill(
              label: '变量回滚',
              selected: _tab == 1,
              onTap: () => setState(() => _tab = 1),
            ),
            _TabPill(
              label: '请求透视',
              selected: _tab == 2,
              onTap: () => setState(() => _tab = 2),
            ),
          ],
        ),
        if (_notice != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0x2058B8FF),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: whisperRim),
            ),
            child: Text(
              _notice!,
              style: const TextStyle(color: ink, fontSize: 12),
            ),
          ),
        ],
        const SizedBox(height: 10),
        if (_tab == 0) _buildOverview(binding),
        if (_tab == 1) _buildCheckpoints(),
        if (_tab == 2) _buildInspector(),
      ],
    );
  }

  Widget _buildOverview(SessionRpBindingSummary binding) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: const Color(0x2491E5D2),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0x4591E5D2)),
        ),
        child: const Row(
          children: [
            Icon(LucideIcons.shieldCheck, size: 15, color: Color(0xFF91E5D2)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                '电脑工具已硬隔离关闭 · 剧情内容不写入现实记忆',
                style: TextStyle(color: ink, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      GlassSurface(
        radius: 16,
        color: const Color(0x90071326),
        edge: whisperRim,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '角色卡：${binding.characterName}',
              style: const TextStyle(
                color: ink,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '世界书：${binding.worldbookName ?? "未绑定"} · 预设：${binding.presetName ?? "默认"} · 玩家人设：${binding.personaName ?? "默认"}',
              style: caption,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('固定当前快照'),
                  selected: binding.pinMode == RpPinMode.pinned,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.controller.setPinMode(RpPinMode.pinned),
                          '已切换为固定当前版本快照',
                        ),
                ),
                ChoiceChip(
                  label: const Text('跟随全局更新'),
                  selected: binding.pinMode == RpPinMode.followGlobal,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.controller.setPinMode(
                            RpPinMode.followGlobal,
                          ),
                          '已切换为跟随工坊全局更新',
                        ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '只读参考现实共享总记忆（默认关）',
                    style: TextStyle(color: muted, fontSize: 12),
                  ),
                ),
                Switch(
                  value: binding.allowSharedMemory,
                  onChanged: _busy
                      ? null
                      : (v) => _run(
                          () => widget.controller.setAllowSharedMemory(v),
                          v ? '已允许单向只读参考共享总记忆' : '已关闭共享总记忆注入',
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      RpStarlightHud(metrics: widget.controller.hudMetrics()),
    ],
  );

  Widget _buildCheckpoints() {
    final list = widget.controller.checkpoints();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '变量检查点回滚仅恢复剧本变量状态，绝不删除历史聊天与现实长期记忆。',
          style: caption,
        ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          const Text('暂无变量快照记录。', style: caption)
        else
          for (final cp in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassSurface(
                radius: 14,
                color: const Color(0x88071326),
                edge: whisperRim,
                padding: const EdgeInsets.all(11),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            cp.label ?? '第 ${cp.turnId} 轮自动快照',
                            style: const TextStyle(
                              color: ink,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(cp.diffSummary, style: caption),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => widget.controller.rollbackToCheckpoint(
                                cp.snapshotId,
                              ),
                              '已回滚变量至「${cp.label ?? "第 ${cp.turnId} 轮"}」（聊天与现实记忆完整保留）',
                            ),
                      child: const Text('回滚变量'),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildInspector() {
    final snap = widget.controller.latestInspect();
    if (snap == null) {
      return const Text('发送一条剧本对话后，可在此查看脱敏后的提示词分段与世界书命中日志。', style: caption);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '估算 Token：${snap.totalEstimatedTokens} / ${snap.tokenBudget}（已自动脱敏 API Key 与请求头）',
          style: caption,
        ),
        const SizedBox(height: 8),
        for (final seg in snap.segments)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GlassSurface(
              radius: 12,
              color: const Color(0x82071326),
              edge: whisperRim,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      seg.label,
                      style: const TextStyle(
                        color: ink,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text('${seg.tokens} tok', style: caption),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
        const Text('世界书命中与未命中诊断', style: caption),
        const SizedBox(height: 6),
        for (final trace in snap.worldbookTrace)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Row(
              children: [
                Icon(
                  trace.hit ? LucideIcons.checkCircle2 : LucideIcons.minusCircle,
                  size: 14,
                  color: trace.hit ? accent : muted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${trace.title} · ${_reasonLabel(trace.reason)}',
                    style: TextStyle(
                      color: trace.hit ? ink : muted,
                      fontSize: 12,
                    ),
                  ),
                ),
                Text('${trace.tokenCost}', style: caption),
              ],
            ),
          ),
      ],
    );
  }

  String _reasonLabel(String reason) => switch (reason) {
    'constant' => '常驻注入',
    'keyword_matched' => '关键词命中',
    'budget_exceeded' => '超出 Token 预算',
    'keyword_not_matched' => '未命中关键词',
    'disabled' => '已禁用',
    _ => reason,
  };
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? const Color(0x3058B8FF) : const Color(0x70071326),
    shape: StadiumBorder(
      side: BorderSide(color: selected ? accent : whisperRim),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? ink : muted,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    ),
  );
}
