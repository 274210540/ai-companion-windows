import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m3_workshop_contract.dart';
import 'theme.dart';

/// Left-island `工坊` workspace view (`v0.10.0` · Update 2).
///
/// Serves as the single global library for character cards, worldbooks,
/// presets, and player personas. Starting a script opens a bound session
/// directly inside the unified「对话」stream without creating a second chat list.
class RpWorkshopView extends StatefulWidget {
  const RpWorkshopView({
    super.key,
    required this.repository,
    required this.pickCardPath,
    required this.onOpenSession,
  });

  final M3WorkshopRepository repository;
  final Future<String?> Function() pickCardPath;
  final ValueChanged<int> onOpenSession;

  @override
  State<RpWorkshopView> createState() => _RpWorkshopViewState();
}

class _RpWorkshopViewState extends State<RpWorkshopView> {
  RpAssetKind _kind = RpAssetKind.character;
  String? _status;
  String? _warning;
  bool _busy = false;

  static const _tabs = [
    (RpAssetKind.character, '角色卡', LucideIcons.sparkles),
    (RpAssetKind.worldbook, '世界书', LucideIcons.bookOpen),
    (RpAssetKind.preset, '写作预设', LucideIcons.slidersHorizontal),
    (RpAssetKind.persona, '玩家人设', LucideIcons.userCircle2),
  ];

  Future<void> _importCard() async {
    if (_busy) return;
    final path = await widget.pickCardPath();
    if (path == null || path.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _status = null;
      _warning = null;
    });
    try {
      final imported = await widget.repository.importCharacterCard(path);
      if (mounted) {
        setState(() {
          _kind = RpAssetKind.character;
          _status = '已导入角色卡「${imported.name}」（保留未知扩展字段，电脑工具自动隔离）';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _warning = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startScript(RpAssetSummary card) async {
    if (_busy) return;
    final worldbooks = widget.repository.listAssets(RpAssetKind.worldbook);
    final presets = widget.repository.listAssets(RpAssetKind.preset);
    final personas = widget.repository.listAssets(RpAssetKind.persona);
    int? chosenWb;
    int? chosenPreset;
    int? chosenPersona;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('开启剧本：${card.name}'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<int?>(
                  initialValue: chosenWb,
                  decoration: const InputDecoration(labelText: '绑定世界书（默认不绑定）'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('不绑定世界书')),
                    for (final w in worldbooks)
                      DropdownMenuItem(value: w.id, child: Text(w.name)),
                  ],
                  onChanged: (v) => setLocal(() => chosenWb = v),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int?>(
                  initialValue: chosenPreset,
                  decoration: const InputDecoration(labelText: '写作预设'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('默认预设')),
                    for (final pr in presets)
                      DropdownMenuItem(value: pr.id, child: Text(pr.name)),
                  ],
                  onChanged: (v) => setLocal(() => chosenPreset = v),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int?>(
                  initialValue: chosenPersona,
                  decoration: const InputDecoration(labelText: '玩家人设'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('默认人设')),
                    for (final pe in personas)
                      DropdownMenuItem(value: pe.id, child: Text(pe.name)),
                  ],
                  onChanged: (v) => setLocal(() => chosenPersona = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始剧本'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final sessionId = await widget.repository.startScriptSession(
        characterId: card.id,
        worldbookId: chosenWb,
        presetId: chosenPreset,
        personaId: chosenPersona,
      );
      widget.onOpenSession(sessionId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _tryDelete(RpAssetSummary item) async {
    if (item.boundSessionCount > 0) {
      setState(
        () => _warning =
            '「${item.name}」仍被 ${item.boundSessionCount} 个活跃剧本会话引用，请先在对应会话中切换为固定快照或解绑后再删除。',
      );
      return;
    }
    setState(() {
      _busy = true;
      _warning = null;
    });
    try {
      await widget.repository.deleteAsset(item.kind, item.id);
      if (mounted) setState(() => _status = '已移除素材「${item.name}」');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final assets = widget.repository.listAssets(_kind);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final tab in _tabs)
              ChoiceChip(
                avatar: Icon(tab.$3, size: 14),
                label: Text(tab.$2),
                selected: _kind == tab.$1,
                onSelected: (_) => setState(() {
                  _kind = tab.$1;
                  _warning = null;
                }),
              ),
            FilledButton.icon(
              style: primaryPill,
              onPressed: _busy ? null : _importCard,
              icon: const Icon(LucideIcons.upload, size: 15),
              label: const Text('导入 PNG / JSON 角色卡'),
            ),
          ],
        ),
        if (_status != null) ...[
          const SizedBox(height: 10),
          Text(_status!, style: const TextStyle(color: accent, fontSize: 12.5)),
        ],
        if (_warning != null) ...[
          const SizedBox(height: 10),
          Text(
            _warning!,
            style: const TextStyle(color: warmGold, fontSize: 12.5),
          ),
        ],
        const SizedBox(height: 12),
        if (assets.isEmpty)
          const GlassSurface(
            radius: 16,
            color: islandGlass,
            edge: whisperRim,
            padding: EdgeInsets.all(16),
            child: Text('暂无该分类素材，支持导入标准 SillyTavern V1/V2/V3 角色卡。', style: caption),
          )
        else
          for (final item in assets)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GlassSurface(
                radius: 16,
                color: islandGlass,
                edge: whisperRim,
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: ink,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (item.specTag != null) ...[
                                const SizedBox(width: 6),
                                Text(item.specTag!, style: caption),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(item.subtitle, style: caption),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (item.kind == RpAssetKind.character) ...[
                      FilledButton(
                        style: primaryPill,
                        onPressed: _busy ? null : () => _startScript(item),
                        child: const Text('开始剧本'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    IconButton(
                      tooltip: '删除素材',
                      onPressed: _busy ? null : () => _tryDelete(item),
                      icon: const Icon(
                        LucideIcons.trash2,
                        size: 16,
                        color: muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
