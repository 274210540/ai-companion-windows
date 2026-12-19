import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'forms.dart';
import 'memory_graph.dart';
import 'store.dart';
import 'theme.dart';

const deletionNotice =
    '原聊天记录仍会保留。旧会话可能从历史看到这条信息。若需移除对应聊天，请另行删除该会话。已发送请求的保留由模型服务管理。';

String displayTime(int value) {
  final time = DateTime.fromMillisecondsSinceEpoch(value);
  String two(int number) => number.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}

class MemoryPage extends StatefulWidget {
  const MemoryPage(
    this.store,
    this.partner, {
    this.pendingOnly = false,
    super.key,
  });
  final Store store;
  final Record partner;
  final bool pendingOnly;
  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

final _lastViews = Expando<Map<int, bool>>();

class _MemoryPageState extends State<MemoryPage> {
  final _query = TextEditingController();
  final _graphKey = GlobalKey();
  bool _immersive = false;
  final _checked = <int>{};
  late bool _universe =
      !widget.pendingOnly && (_lastViews[widget.store]?[_id] ?? false);
  late String _status = widget.pendingOnly ? 'pending' : 'all';
  String? _category;
  bool _onlyPinned = false;
  bool _recentFirst = true;
  bool _reviewing = false;
  int? _selectedId;
  String? _feedback;
  String? _error;
  late final Set<int> _newlyAdded = _recentMemoryIds();
  int get _id => widget.partner['id'] as int;

  Set<int> _recentMemoryIds() {
    final cutoff = DateTime.now().millisecondsSinceEpoch - 12000;
    return {
      for (final row in widget.store.availableMemories(
        _id,
        includePending: true,
      ))
        if ((row['updated'] as int? ?? 0) >= cutoff) row['id'] as int,
    };
  }
  bool get _hasFilters =>
      _query.text.trim().isNotEmpty ||
      _category != null ||
      _onlyPinned ||
      _status != 'all';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Record> _matching() {
    final results = widget.store
        .availableMemories(_id, includePending: true, search: _query.text)
        .where(
          (row) =>
              (_status == 'all' ||
                  row['state'] == _status ||
                  (_status == 'auto' && row['automatic'] == 1) ||
                  (_status == 'timeline' &&
                      row['partner_id'] == _id &&
                      row['state'] == 'confirmed' &&
                      (row['type'] == '关系里程碑' ||
                          row['type'] == '共同经历' ||
                          row['kind'] == '未来安排' ||
                          row['kind'] == '个人事件'))) &&
              (_category == null || row['type'] == _category) &&
              (!_onlyPinned || row['pinned'] == 1),
        )
        .toList();
    results.sort((a, b) {
      if (_status == 'timeline') {
        String date(Record row) => row['event_day'] as String? ?? '';
        return date(b).compareTo(date(a));
      }
      if (!_recentFirst) {
        final pin = (b['pinned'] as int).compareTo(a['pinned'] as int);
        if (pin != 0) return pin;
      }
      final updated = (b['updated'] as int).compareTo(a['updated'] as int);
      return updated == 0
          ? (b['id'] as int).compareTo(a['id'] as int)
          : updated;
    });
    return results;
  }

  void _view(bool universe) {
    _universe = universe;
    final views = _lastViews[widget.store] ??= {};
    views[_id] = universe;
  }

  void _change(VoidCallback action) {
    setState(() {
      action();
      final seen = _matching().map((row) => row['id'] as int).toSet();
      if (!seen.contains(_selectedId)) _selectedId = null;
      _checked.retainAll(seen);
    });
  }

  void _clearFilters() => _change(() {
    _query.clear();
    _category = null;
    _status = 'all';
    _onlyPinned = false;
    _reviewing = false;
    _checked.clear();
  });

  void _selectStatus(String status) => _change(() {
    _status = status;
    if (status == 'timeline') _view(false);
    if (status != 'pending') {
      _reviewing = false;
      _checked.clear();
    }
  });

  Future<void> _semantic() async {
    final on = widget.store.semanticEnabled(_id);
    if (!on &&
        !await confirmAction(
          context,
          '启用模型辅助整理？',
          '每轮结束后，除简短问候等内容外，会将本会话最近最多四条用户消息和本轮输入额外发给当前伙伴的模型，可能产生费用。提取建议仅当前伙伴可见。关闭后仍保留本地筛选。',
          action: '启用',
        )) {
      return;
    }
    if (mounted) _update(() => widget.store.setSemantic(_id, !on));
  }

  Future<void> _portrait() async {
    final entries = widget.store.profiles(_id);
    var draft = entries.firstOrNull?['body'] as String? ?? '';
    var revision = 0;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => FormDialog(
          title: '相处画像',
          titleIcon: LucideIcons.history,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '记录相处时逐渐形成的偏好。仅当前伙伴可用，随聊天发给模型。不会覆盖原始人设。',
                style: caption,
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: ValueKey(revision),
                initialValue: draft,
                onChanged: (value) => draft = value,
                minLines: 3,
                maxLines: 7,
                maxLength: 800,
                decoration: const InputDecoration(labelText: '相处方式与偏好'),
              ),
              for (final version in entries)
                ListTile(
                  title: Text(
                    version['body'] == '' ? '空白画像' : version['body'] as String,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(displayTime(version['created'] as int)),
                  trailing: TextButton(
                    onPressed: () => refresh(() {
                      draft = version['body'] as String;
                      revision++;
                    }),
                    child: const Text('恢复此版'),
                  ),
                ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx, draft),
              child: const Text('保存新版本'),
            ),
          ],
        ),
      ),
    );
    if (result != null && mounted) {
      _update(() => widget.store.saveProfile(_id, result));
    }
  }

  Future<void> _edit([Record? memory]) async {
    final before = memory == null
        ? widget.store
              .availableMemories(_id, includePending: true)
              .map((r) => r['id'] as int)
              .toSet()
        : null;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MemoryForm(widget.store, _id, memory: memory),
    );
    if (mounted) {
      _change(() {
        if (saved == true && before != null) {
          for (final row in widget.store.availableMemories(
            _id,
            includePending: true,
          )) {
            final id = row['id'] as int;
            if (!before.contains(id)) _newlyAdded.add(id);
          }
        }
      });
    }
  }

  Future<void> _promote(Record memory) async {
    if (widget.store.partner(_id)?['memory_isolated'] != 0) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('当前伙伴已隔离'),
          content: const Text(
            '隔离期间不能提升记忆。如需单独分享一条信息，可在系统设置中手动新增。关闭「管理 → 隔离记忆」会同时开启伙伴互通。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          MemoryForm.shared(widget.store, fromPartner: _id, original: memory),
    );
    if (mounted && saved == true) _change(() => _feedback = '已提升至共享总记忆。');
  }

  Future<void> _delete([Record? memory]) async {
    final clear = memory == null;
    final confirmed = await confirmAction(
      context,
      clear ? '清空伙伴的记忆和画像版本？' : '删除这条记忆？',
      '已提升的共享副本需到系统设置中另行删除。$deletionNotice',
      action: clear ? '清空' : '删除',
    );
    if (!mounted || !confirmed) return;
    _update(() {
      if (clear) {
        widget.store.clearMemories(_id);
      } else {
        widget.store.deleteMemory(_id, memory['id'] as int);
      }
    });
  }

  void _update(VoidCallback action) {
    try {
      action();
      _change(() => _error = null);
    } catch (_) {
      setState(() => _error = '无法更新记忆，请检查本地磁盘。');
    }
  }

  bool _eligible(Record row) =>
      row['partner_id'] == _id && row['state'] == 'pending';

  List<Record> _pendingSelection() => _checked.isEmpty
      ? const []
      : _matching()
            .where((row) => _eligible(row) && _checked.contains(row['id']))
            .toList();

  void _toggleReview() => _change(() {
    _reviewing = !_reviewing;
    _checked.clear();
    if (_reviewing) {
      _status = 'pending';
      _view(false);
    }
  });

  Future<void> _approveBatch() async {
    final selected = _pendingSelection();
    if (selected.isEmpty) return;
    final approved = <Record>[];
    final conflicts = <({Record incoming, Record existing})>[];
    final failed = <Record>[];
    for (final row in selected) {
      try {
        widget.store.saveMemory(
          _id,
          row['id'] as int,
          row['type'] as String,
          row['label'] as String,
          row['body'] as String,
          pinned: row['pinned'] == 1,
        );
        approved.add(row);
      } on MemoryConflict catch (error) {
        conflicts.add((incoming: row, existing: error.existing));
      } catch (_) {
        failed.add(row);
      }
    }
    _change(() {
      _checked.removeAll(approved.map((row) => row['id']));
      _feedback =
          '已确认 ${approved.length} 条，${conflicts.length + failed.length} 条需要检查。';
    });
    final review = await showDialog<Record>(
      context: context,
      builder: (context) => FormDialog(
        title: '批量审核结果',
        titleIcon: LucideIcons.listChecks,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (approved.isNotEmpty) ...[
              Text(
                '已确认 ${approved.length} 条',
                style: const TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
              for (final row in approved)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(_entryTitle(row), style: caption),
                ),
            ],
            if (conflicts.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text(
                '同标签的值需要逐条确认',
                style: TextStyle(color: lavender, fontWeight: FontWeight.w700),
              ),
              for (final item in conflicts)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.incoming['label'] as String,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 7),
                      _ConflictValue('原值', item.existing['body'] as String),
                      const SizedBox(height: 4),
                      _ConflictValue(
                        '候选',
                        item.incoming['body'] as String,
                        proposed: true,
                      ),
                      TextButton.icon(
                        onPressed: () => Navigator.pop(context, item.incoming),
                        icon: const Icon(LucideIcons.arrowRight, size: 15),
                        label: const Text('审阅此条'),
                      ),
                    ],
                  ),
                ),
            ],
            if (failed.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text('保存失败 ${failed.length} 条，仍处于待确认。', style: caption),
              for (final row in failed) Text(_entryTitle(row), style: caption),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
    if (mounted && review != null) await _edit(review);
  }

  Future<void> _deleteBatch() async {
    final selected = _pendingSelection();
    if (selected.isEmpty) return;
    final confirmed = await confirmAction(
      context,
      '删除选中的 ${selected.length} 条候选？',
      deletionNotice,
    );
    if (!mounted || !confirmed) return;
    var removed = 0;
    for (final row in selected) {
      try {
        final id = row['id'] as int;
        widget.store.deleteMemory(_id, id);
        _checked.remove(id);
        removed++;
      } catch (_) {
        // Other selected candidates can still be removed.
      }
    }
    _change(
      () => _feedback = '已删除 $removed 条，${selected.length - removed} 条需要重试。',
    );
  }

  String _entryTitle(Record row) {
    final label = row['label'] as String;
    final body = (row['body'] as String).replaceAll(RegExp(r'\s+'), ' ');
    final preview = body.characters.take(35).toString();
    return label.isEmpty ? preview : label;
  }

  Widget _timelineItem(List<Record> items, int index) {
    final item = items[index];
    final day = item['event_day'] as String?;
    final group = index == 0 || items[index - 1]['event_day'] != day;
    final color = Theme.of(context).colorScheme.primary;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                if (group) ...[
                  const SizedBox(height: 6),
                  Icon(LucideIcons.circleDot, size: 14, color: color),
                  const SizedBox(height: 5),
                ],
                Expanded(
                  child: Container(
                    width: 1,
                    color: color.withValues(alpha: .32),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (group)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 2, 0, 6),
                    child: Text(
                      day ?? '日期待补充',
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                _card(item),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(
    Record memory, {
    VoidCallback? close,
    bool picker = false,
    bool inInspector = false,
  }) {
    final keyword = _query.text.trim();
    if (memory['partner_id'] != _id) {
      return _MemoryCard(memory, keyword: keyword, inInspector: inInspector);
    }
    final id = memory['id'] as int;
    final message = (memory['evidence_id'] ?? memory['source_id']) as int?;
    return _MemoryCard(
      memory,
      keyword: keyword,
      inInspector: inInspector,
      checked: picker && _eligible(memory) ? _checked.contains(id) : null,
      onCheck: (selected) => setState(() {
        if (selected == true) {
          _checked.add(id);
        } else {
          _checked.remove(id);
        }
      }),
      source: message == null
          ? null
          : () {
              final session = widget.store.sourceSession(_id, message);
              if (session == null) {
                close?.call();
                setState(() => _error = '来源会话已删除。');
                return;
              }
              close?.call();
              Navigator.pop(context, (session: session, message: message));
            },
      promote: memory['state'] == 'confirmed' && memory['shared_id'] == null
          ? () {
              close?.call();
              _promote(memory);
            }
          : null,
      edit: () {
        close?.call();
        _edit(memory);
      },
      pin: () {
        close?.call();
        _update(() => widget.store.pinMemory(_id, id, memory['pinned'] != 1));
      },
      delete: () {
        close?.call();
        _delete(memory);
      },
    );
  }

  Widget _inspector(
    Record selected,
    List<Record> entries,
    ValueChanged<Record> choose, {
    VoidCallback? close,
    VoidCallback? dismiss,
  }) {
    final related = <({Record memory, String reason})>[];
    for (final other in entries) {
      if (other['id'] == selected['id']) continue;
      if (memoryRelationReason(selected, other) case final reason?) {
        related.add((memory: other, reason: reason));
      }
      if (related.length == 8) break;
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '记忆详情',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              if (close != null || dismiss != null)
                IconButton(
                  tooltip: '关闭详情',
                  onPressed: dismiss ?? close,
                  icon: const Icon(LucideIcons.x, size: 18),
                ),
            ],
          ),
          _card(selected, close: close, inInspector: true),
          if (related.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.only(top: 4, bottom: 5),
              child: Text('相关记忆', style: caption),
            ),
            for (final item in related)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _entryTitle(item.memory),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(item.reason, style: caption),
                trailing: const Icon(LucideIcons.chevronRight, size: 16),
                onTap: () => choose(item.memory),
              ),
          ],
        ],
      ),
    );
  }

  Widget _toolbar(bool isolated) => LayoutBuilder(
    builder: (_, constraints) {
      final privacy = isolated
          ? '记忆隔离中 · 不参与伙伴互通和总库读取。已提升的副本仍由总库管理。'
          : '伙伴互通中 · 双方未隔离时互通已确认的记忆。已提升的内容仅通过总库共享。';
      final query = TextField(
        controller: _query,
        onChanged: (_) => _change(() {}),
        decoration: InputDecoration(
          hintText: '搜索正文或标签',
          prefixIcon: const Icon(LucideIcons.search, size: 19),
          isDense: true,
          filled: true,
          fillColor: rail,
          suffixIcon: _query.text.isEmpty
              ? null
              : IconButton(
                  tooltip: '清除关键词',
                  onPressed: () => _change(_query.clear),
                  icon: const Icon(LucideIcons.x, size: 17),
                ),
        ),
      );
      final views = segmentTrack(
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
              value: false,
              icon: Icon(LucideIcons.list, size: 17),
              label: Text('列表'),
            ),
            ButtonSegment(
              value: true,
              icon: Icon(LucideIcons.orbit, size: 17),
              label: Text('宇宙'),
            ),
          ],
          selected: {_universe},
          onSelectionChanged: (selected) => _change(() {
            _view(selected.single);
            _reviewing = false;
            _checked.clear();
          }),
        ),
      );
      final settings = PopupMenuButton<String>(
        tooltip: '记忆管理',
        icon: const Icon(LucideIcons.ellipsis, size: 21),
        onSelected: (action) {
          if (action == 'semantic') {
            _semantic();
          } else if (action == 'portrait') {
            _portrait();
          } else if (action == 'isolation') {
            _update(() => widget.store.setMemoryIsolation(_id, !isolated));
          } else {
            _delete();
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: 'semantic',
            checked: widget.store.semanticEnabled(_id),
            child: const Text('模型辅助整理'),
          ),
          const PopupMenuItem(value: 'portrait', child: Text('相处画像与版本')),
          CheckedPopupMenuItem(
            value: 'isolation',
            checked: isolated,
            child: const Text('隔离记忆'),
          ),
          PopupMenuItem(
            value: 'clear',
            enabled: widget.store.deletionCounts(_id).memories > 0,
            child: const Text('清空本伙伴记忆'),
          ),
        ],
      );
      final privacyStatus = Tooltip(
        message: privacy,
        child: Semantics(
          label: privacy,
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isolated ? LucideIcons.lock : LucideIcons.users,
                color: lavender,
                size: 17,
              ),
              if (constraints.maxWidth >= 630) ...[
                const SizedBox(width: 6),
                Text(isolated ? '记忆隔离中' : '伙伴互通中', style: caption),
              ],
            ],
          ),
        ),
      );
      final compact = constraints.maxWidth < 410;
      return Column(
        children: [
          if (compact) query,
          Row(
            children: [
              if (!compact) ...[
                Expanded(child: query),
                const SizedBox(width: 10),
              ],
              views,
              if (compact) const Spacer() else const SizedBox(width: 12),
              privacyStatus,
              settings,
            ],
          ),
        ],
      );
    },
  );

  Widget _filterBar(int pending) => LayoutBuilder(
    builder: (_, constraints) => Wrap(
      spacing: 6,
      runSpacing: 1,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (value, label) in [
          ('all', '全部'),
          ('pending', pending == 0 ? '待确认' : '待确认 $pending'),
          ('confirmed', '已确认'),
          ('auto', '自动保存'),
          ('timeline', '事件时间线'),
        ])
          ChoiceChip(
            label: Text(label),
            selected: _status == value,
            onSelected: (_) => _selectStatus(value),
            selectedColor: glassSelected,
            backgroundColor: cardGlass,
            labelStyle: TextStyle(
              fontFamily: 'Microsoft YaHei UI',
              color: _status == value ? accent : muted,
            ),
            side: BorderSide(
              color: _status == value ? hairlineStrong : hairline,
            ),
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
          ),
        if (constraints.maxWidth < 730)
          _compactFilters()
        else ...[
          DropdownButton<String>(
            value: _category ?? 'all',
            isDense: true,
            underline: const SizedBox.shrink(),
            items: [
              const DropdownMenuItem(value: 'all', child: Text('全部类别')),
              for (final category in memoryTypes)
                DropdownMenuItem(value: category, child: Text(category)),
            ],
            onChanged: (value) =>
                _change(() => _category = value == 'all' ? null : value),
          ),
          FilterChip(
            label: const Text('置顶'),
            selected: _onlyPinned,
            onSelected: (value) => _change(() => _onlyPinned = value),
            selectedColor: leaf,
            backgroundColor: Colors.transparent,
            side: BorderSide.none,
            visualDensity: VisualDensity.compact,
          ),
          if (!_universe)
            DropdownButton<bool>(
              value: _recentFirst,
              isDense: true,
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(value: true, child: Text('最近更新')),
                DropdownMenuItem(value: false, child: Text('置顶优先')),
              ],
              onChanged: (value) => _change(() => _recentFirst = value!),
            ),
        ],
        if (_hasFilters)
          TextButton(onPressed: _clearFilters, child: const Text('清除筛选')),
      ],
    ),
  );

  Widget _compactFilters() => PopupMenuButton<String>(
    tooltip: '更多筛选',
    icon: Icon(
      LucideIcons.slidersHorizontal,
      color: _category != null || _onlyPinned || !_recentFirst
          ? lavender
          : muted,
      size: 19,
    ),
    onSelected: (option) => _change(() {
      switch (option) {
        case 'pin':
          _onlyPinned = !_onlyPinned;
        case 'recent':
          _recentFirst = true;
        case 'pinnedFirst':
          _recentFirst = false;
        default:
          _category = option == 'all' ? null : option;
      }
    }),
    itemBuilder: (_) => [
      CheckedPopupMenuItem(
        value: 'all',
        checked: _category == null,
        child: const Text('全部类别'),
      ),
      for (final category in memoryTypes)
        CheckedPopupMenuItem(
          value: category,
          checked: category == _category,
          child: Text(category),
        ),
      const PopupMenuDivider(),
      CheckedPopupMenuItem(
        value: 'pin',
        checked: _onlyPinned,
        child: const Text('置顶'),
      ),
      if (!_universe) ...[
        const PopupMenuDivider(),
        CheckedPopupMenuItem(
          value: 'recent',
          checked: _recentFirst,
          child: const Text('最近更新'),
        ),
        CheckedPopupMenuItem(
          value: 'pinnedFirst',
          checked: !_recentFirst,
          child: const Text('置顶优先'),
        ),
      ],
    ],
  );

  void _pickNode(Record selected, List<Record> entries, {required bool wide}) {
    setState(() => _selectedId = selected['id'] as int);
    if (wide) return;
    var current = selected;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: surface,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .68,
        child: StatefulBuilder(
          builder: (_, update) => _inspector(current, entries, (record) {
            update(() => current = record);
            if (mounted) setState(() => _selectedId = record['id'] as int);
          }, close: () => Navigator.pop(sheet)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isolated = widget.store.partner(_id)?['memory_isolated'] != 0;
    final entries = _matching();
    final pending = widget.store.pendingMemoryCount(_id);
    final name = widget.partner['name'] as String;
    final marked = _pendingSelection();
    final graph = LayoutBuilder(
      key: _graphKey,
      builder: (_, constraints) {
        final wide = constraints.maxWidth >= 850;
        final selected = entries
            .where((row) => row['id'] == _selectedId)
            .firstOrNull;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: MemoryGraph(
                partnerName: name,
                immersive: _immersive,
                onToggleView: () => setState(() => _immersive = !_immersive),
                memories: entries,
                avatar: widget.partner['avatar'] == null
                    ? null
                    : PartnerAvatar(
                        widget.store,
                        widget.partner,
                        size: 82,
                        showRing: false,
                      ),
                selectedId: _selectedId,
                highlightMatches: _query.text.trim().isNotEmpty,
                newlyAddedIds: _newlyAdded,
                autoFocusSelection: true,
                onResetSelection: () => setState(() => _selectedId = null),
                onOpen: (row) => _pickNode(row, entries, wide: wide),
              ),
            ),
            if (wide && selected != null) ...[
              const SizedBox(width: 12),
              SizedBox(
                width: 294,
                child: GlassSurface(
                  radius: panelRadius,
                  color: glassComposer,
                  blur: 16,
                  child: Material(
                    type: MaterialType.transparency,
                    child: _inspector(
                      selected,
                      entries,
                      (row) => _pickNode(row, entries, wide: true),
                      dismiss: () => setState(() => _selectedId = null),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
    if (_immersive) {
      return Dialog.fullscreen(
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                setState(() => _immersive = false),
          },
          child: Focus(autofocus: true, child: graph),
        ),
      );
    }
    return FormDialog(
      eyebrow: '记忆库与星图',
      title: '$name的记忆',
      titleIcon: LucideIcons.orbit,
      width: 1120,
      scrollBody: false,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toolbar(isolated),
          const SizedBox(height: 2),
          _filterBar(pending),
          if (_feedback != null || _error != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                _error ?? _feedback!,
                style: caption.copyWith(
                  color: _error == null
                      ? accent
                      : Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          const SizedBox(height: 7),
          if (entries.isEmpty && (!_universe || _hasFilters))
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        LucideIcons.sparkles,
                        color: lavender,
                        size: 26,
                      ),
                      const SizedBox(height: 9),
                      Text(_hasFilters ? '没有符合筛选条件的记忆' : '还没有记忆'),
                      if (_hasFilters)
                        TextButton(
                          onPressed: _clearFilters,
                          child: const Text('清除筛选条件'),
                        ),
                    ],
                  ),
                ),
              ),
            )
          else if (_universe)
            Expanded(child: graph)
          else
            Expanded(
              child: ListView.builder(
                itemCount: entries.length,
                itemBuilder: (_, index) => _status == 'timeline'
                    ? _timelineItem(entries, index)
                    : _card(entries[index], picker: _reviewing),
              ),
            ),
        ],
      ),
      actions: [
        if (pending > 0 || _reviewing)
          TextButton(
            onPressed: _toggleReview,
            child: Text(_reviewing ? '退出多选' : '多选审核'),
          ),
        if (_reviewing) ...[
          TextButton(
            onPressed: marked.isEmpty ? null : _deleteBatch,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('删除所选'),
          ),
          FilledButton(
            onPressed: marked.isEmpty ? null : _approveBatch,
            child: Text('确认所选 ${marked.length}'),
          ),
        ] else
          FilledButton.icon(
            onPressed: _edit,
            icon: const Icon(LucideIcons.plus, size: 19),
            label: const Text('新增记忆'),
          ),
      ],
    );
  }
}

class _MemoryCard extends StatelessWidget {
  const _MemoryCard(
    this.memory, {
    this.edit,
    this.promote,
    this.pin,
    this.delete,
    this.source,
    this.checked,
    this.onCheck,
    this.inInspector = false,
    required this.keyword,
  });
  final Record memory;
  final VoidCallback? edit;
  final VoidCallback? promote;
  final VoidCallback? pin;
  final VoidCallback? delete;
  final VoidCallback? source;
  final bool? checked;
  final ValueChanged<bool?>? onCheck;
  final bool inInspector;
  final String keyword;

  TextSpan _highlight(String content, TextStyle style) {
    if (keyword.isEmpty) return TextSpan(text: content, style: style);
    final matches = RegExp(
      RegExp.escape(keyword),
      caseSensitive: false,
    ).allMatches(content);
    final parts = <TextSpan>[];
    var cursor = 0;
    for (final match in matches) {
      parts.add(TextSpan(text: content.substring(cursor, match.start)));
      parts.add(
        TextSpan(
          text: match.group(0),
          style: const TextStyle(
            color: Color(0xFF090F21),
            backgroundColor: lavender,
          ),
        ),
      );
      cursor = match.end;
    }
    parts.add(TextSpan(text: content.substring(cursor)));
    return TextSpan(style: style, children: parts);
  }

  @override
  Widget build(BuildContext context) {
    final pending = memory['state'] == 'pending';
    final pinned = memory['pinned'] == 1;
    final temporal = memory['temporal'] as String?;
    final validUntil = memory['valid_until'] as int?;
    final shared = memory['shared_from'] as String?;
    final sourceId = memory['evidence_id'] ?? memory['source_id'];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: inInspector
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(13, 5, 9, 10),
      decoration: inInspector
          ? null
          : glassCard(
              edge: checked == true ? hairlineStrong : hairline,
              color: checked == true
                  ? glassSelected
                  : pending
                  ? Color.alphaBlend(
                      lavender.withValues(alpha: .065),
                      cardGlass,
                    )
                  : cardGlass,
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (checked != null)
            Checkbox(value: checked, onChanged: onCheck, semanticLabel: '选择候选'),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            starDot(
                              orbitColors[memoryTypes
                                  .indexOf(memory['type'] as String? ?? '')
                                  .clamp(0, 4)],
                            ),
                            Text.rich(
                              _highlight(
                                "${memory['type']}${memory['label'] == '' ? '' : " · ${memory['label']}"}",
                                const TextStyle(
                                  color: accent,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            if (pending)
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: lavender.withValues(alpha: .12),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    '待确认',
                                    style: TextStyle(
                                      color: lavender,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ),
                            if (temporal == 'temporary' || temporal == 'past')
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color:
                                      (temporal == 'temporary'
                                              ? warmGold
                                              : subtle)
                                          .withValues(alpha: .14),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    temporal == 'past'
                                        ? '已过期'
                                        : validUntil == null
                                        ? '限时状态'
                                        : '限时 · 至 ${DateTime.fromMillisecondsSinceEpoch(validUntil).toIso8601String().substring(0, 10)}',
                                    style: TextStyle(
                                      color: temporal == 'temporary'
                                          ? warmGold
                                          : muted,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (pin != null)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: pinned ? '取消置顶' : '置顶',
                        onPressed: pin,
                        icon: Icon(
                          pinned ? LucideIcons.pinOff : LucideIcons.pin,
                          size: 17,
                          color: pinned ? lavender : muted,
                        ),
                      ),
                    if (edit != null && delete != null)
                      PopupMenuButton<String>(
                        tooltip: '记忆操作',
                        icon: const Icon(
                          LucideIcons.ellipsis,
                          size: 19,
                          color: muted,
                        ),
                        onSelected: (value) {
                          switch (value) {
                            case 'edit':
                              edit!();
                            case 'promote':
                              promote!();
                            case 'delete':
                              delete!();
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'edit', child: Text('编辑')),
                          if (promote != null)
                            const PopupMenuItem(
                              value: 'promote',
                              child: Text('提升为共享记忆'),
                            ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('删除'),
                          ),
                        ],
                      ),
                  ],
                ),
                SelectableText.rich(
                  _highlight(memory['body'] as String, bodyText),
                ),
                const SizedBox(height: 5),
                Text(
                  [
                    if (!pending) memory['automatic'] == 1 ? '自动保存' : '已确认',
                    if (memory['kind'] != null) memory['kind'],
                    if (memory['event_day'] != null) memory['event_day'],
                    if (memory['domain'] != null) '专属 · ${memory['domain']}',
                    if (memory['shared_id'] != null)
                      '已提升至总库'
                    else if (memory['managed_source'] != null)
                      '仅当前伙伴可用',
                    displayTime(memory['updated'] as int),
                    if (shared != null)
                      '共享自 $shared'
                    else if (sourceId == null)
                      '无关联消息'
                    else
                      '来自聊天消息 #$sourceId',
                  ].join(' · '),
                  style: caption,
                ),
                if (memory['reason'] != null)
                  Text(
                    '依据 · ${memory['reason']}   重要性 ${memory['importance']}   置信度 ${memory['confidence']}${memory['related'] == null ? "" : "   关联 #${memory['related']}"}',
                    style: caption.copyWith(color: lavender),
                  ),
                if (source != null || (pending && edit != null))
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (pending && edit != null)
                          FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 34),
                              foregroundColor: lavender,
                              backgroundColor: lavender.withValues(alpha: .13),
                            ),
                            onPressed: edit,
                            child: const Text('审阅并确认'),
                          ),
                        if (source != null)
                          TextButton.icon(
                            onPressed: source,
                            icon: const Icon(
                              LucideIcons.arrowUpRight,
                              size: 14,
                            ),
                            label: const Text('查看来源'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ConflictValue extends StatelessWidget {
  const _ConflictValue(this.label, this.body, {this.proposed = false});

  final String label;
  final String body;
  final bool proposed;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: proposed
          ? Color.alphaBlend(lavender.withValues(alpha: .1), rail)
          : rail,
      borderRadius: BorderRadius.circular(9),
    ),
    child: Text(
      '$label · $body',
      style: bodyText.copyWith(color: proposed ? lavender : muted),
    ),
  );
}

class MemoryForm extends StatefulWidget {
  const MemoryForm(this.store, int partner, {this.memory, super.key})
    : partnerId = partner,
      fromPartner = null,
      original = null,
      initialBody = null;
  const MemoryForm.shared(
    this.store, {
    this.memory,
    this.fromPartner,
    this.original,
    this.initialBody,
    super.key,
  }) : partnerId = null;
  final Store store;
  final int? partnerId;
  final int? fromPartner;
  final Record? original;
  final String? initialBody;
  final Record? memory;
  @override
  State<MemoryForm> createState() => _MemoryFormState();
}

class _MemoryFormState extends State<MemoryForm> {
  final _form = GlobalKey<FormState>();
  bool get _shared => widget.partnerId == null;
  late final _eventDay = TextEditingController(
    text: widget.memory?['event_day'] as String?,
  );
  bool get _hasDay =>
      !_shared &&
      (widget.memory?['kind'] != null || _type == '关系里程碑' || _type == '共同经历');
  Record? get _seed => widget.memory ?? widget.original;
  late String _type = switch (_seed?['type']) {
    '喜好／雷点' when _shared => '偏好',
    String type when _shared && !sharedMemoryTypes.contains(type) => '其他',
    String type => type,
    _ => memoryTypes.first,
  };
  late final _tag = TextEditingController(text: _seed?['label'] as String?);
  late final _body = TextEditingController(
    text: _seed?['body'] as String? ?? widget.initialBody,
  );
  late bool _pinned = _seed?['pinned'] == 1;
  String? _error;
  bool get _pending => widget.memory?['state'] == 'pending';

  @override
  void dispose() {
    _eventDay.dispose();
    _tag.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save({
    bool confirm = true,
    int? replace,
    bool keepBoth = false,
  }) async {
    if (!_form.currentState!.validate()) return;
    try {
      if (_shared) {
        widget.store.saveSharedMemory(
          widget.memory?['id'] as int?,
          _type,
          _tag.text,
          _body.text,
          pinned: _pinned,
          replaceId: replace,
          fromPartner: widget.fromPartner,
          fromMemory: widget.original?['id'] as int?,
        );
      } else {
        widget.store.saveMemory(
          widget.partnerId!,
          widget.memory?['id'] as int?,
          _type,
          _tag.text,
          _body.text,
          confirmed: confirm,
          keepBoth: keepBoth,
          eventDay: _hasDay ? _eventDay.text.trim() : null,
          pinned: _pinned,
          replaceId: replace,
        );
      }
      Navigator.pop(context, true);
    } on MemoryConflict catch (error) {
      if (!mounted) return;
      final old = error.existing;
      final similar = old['similar'] == 1;
      final useNew = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(similar ? '这两条记忆很相似' : '该标签已有一条已确认记忆'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _ConflictValue('原值', old['body'] as String),
                  const SizedBox(height: 7),
                  _ConflictValue('新值', _body.text.trim(), proposed: true),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'ignore'),
              child: Text(similar ? '忽略新候选' : '保留旧值'),
            ),
            if (similar &&
                (old['label'] == '' || old['label'] != _tag.text.trim()))
              TextButton(
                onPressed: () => Navigator.pop(context, 'both'),
                child: const Text('保留两条'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'replace'),
              child: Text(similar ? '合并替换' : '使用新值'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (useNew == 'replace') await _save(replace: old['id'] as int);
      if (useNew == 'both') await _save(keepBoth: true);
      if (similar && useNew == 'ignore') {
        widget.store.deleteMemory(
          widget.partnerId!,
          widget.memory!['id'] as int,
        );
        if (mounted) Navigator.pop(context, true);
      }
    } catch (_) {
      setState(() => _error = '无法保存记忆，请检查本地磁盘。');
    }
  }

  Widget _bodyField() => TextFormField(
    controller: _body,
    minLines: 3,
    maxLines: 8,
    decoration: const InputDecoration(labelText: '正文'),
    validator: (value) => checkText(value, 4000, required: true),
  );

  @override
  Widget build(BuildContext context) => FormDialog(
    title: widget.original != null
        ? '提升为共享记忆'
        : _shared
        ? (widget.memory == null ? '新增共享记忆' : '编辑共享记忆')
        : widget.memory == null
        ? '新增记忆'
        : _pending
        ? '确认候选记忆'
        : '编辑记忆',
    titleIcon: _pending ? LucideIcons.listChecks : LucideIcons.bookmark,
    body: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_shared && widget.memory?['shared_id'] != null)
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: glassCard(
                color: lavender.withValues(alpha: .10),
                radius: 11,
                edge: lavender.withValues(alpha: .32),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(LucideIcons.info, size: 15, color: lavender),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '共享总库存在独立副本，修改原件不会同步变更副本。',
                      style: TextStyle(color: ink, fontSize: 12.5, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          if (_shared)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                [
                  '总库启用时，未隔离的伙伴可读取这条内容，相关对话可能将它发送给模型供应商。',
                  if (widget.original != null)
                    '原件将仅供当前伙伴使用。共享副本独立保留，重新隔离或删除原件不会撤回副本。',
                ].join('\n'),
                style: const TextStyle(color: accent, height: 1.55),
              ),
            ),
          if (_shared) ...[_bodyField(), const SizedBox(height: 12)],
          DropdownButtonFormField<String>(
            initialValue: _type,
            decoration: const InputDecoration(labelText: '类型'),
            items: (_shared ? sharedMemoryTypes : memoryTypes)
                .map((type) => DropdownMenuItem(value: type, child: Text(type)))
                .toList(),
            onChanged: (type) => setState(() => _type = type!),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _tag,
            decoration: const InputDecoration(
              labelText: '标签（选填）',
              helperText: '给互斥事实使用同一个标签',
            ),
            validator: (value) => checkText(value, 80),
          ),
          const SizedBox(height: 12),
          if (!_shared) _bodyField(),
          if (_hasDay) ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _eventDay,
              decoration: const InputDecoration(
                labelText: '事件日期（选填）',
                helperText: '格式为 YYYY-MM-DD 或 YYYY-MM，日期不详可留空',
              ),
              validator: (value) {
                final day = value!.trim();
                if (day.isEmpty || day == widget.memory?['event_day']) {
                  return null;
                }
                final full = day.length == 7 ? '$day-01' : day;
                final date = DateTime.tryParse(full);
                if (date == null ||
                    full.length != 10 ||
                    date.toIso8601String().substring(0, 10) != full) {
                  return '请核对日期';
                }
                return null;
              },
            ),
          ],
          const SizedBox(height: 6),
          CheckboxListTile(
            value: _pinned,
            contentPadding: EdgeInsets.zero,
            title: const Text('置顶'),
            onChanged: (value) => setState(() => _pinned = value ?? false),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      if (_pending)
        OutlinedButton(
          onPressed: () => _save(confirm: false),
          child: const Text('留待确认'),
        ),
      FilledButton(
        onPressed: _save,
        child: Text(
          widget.original != null
              ? '确认提升'
              : _shared
              ? '保存共享记忆'
              : _pending
              ? '确认并保存'
              : '保存记忆',
        ),
      ),
    ],
  );
}
