import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'memory.dart' show displayTime;
import 'store.dart';
import 'theme.dart';

class ChatSearchState {
  String query = '';
  String? role;
  bool currentSessionOnly = false;
  int? sessionId;
  int loaded = 0;
  double offset = 0;
}

class ChatSearchDialog extends StatefulWidget {
  const ChatSearchDialog({
    super.key,
    required this.store,
    required this.partnerId,
    required this.sessionId,
    required this.saved,
  });

  final Store store;
  final int partnerId;
  final int? sessionId;
  final ChatSearchState saved;

  @override
  State<ChatSearchDialog> createState() => _ChatSearchDialogState();
}

class _ChatSearchDialogState extends State<ChatSearchDialog> {
  static const _pageSize = 30;
  late final TextEditingController _query;
  late final ScrollController _scroll;
  final _hits = <Record>[];
  Timer? _debounce;
  int? _next;
  bool _failed = false;
  ChatSearchState get _saved => widget.saved;

  @override
  void initState() {
    super.initState();
    if (_saved.currentSessionOnly && _saved.sessionId != widget.sessionId) {
      _saved.loaded = 0;
      _saved.offset = 0;
    }
    if (widget.sessionId == null) _saved.currentSessionOnly = false;
    _saved.sessionId = widget.sessionId;
    _query = TextEditingController(text: _saved.query);
    _scroll = ScrollController(
      initialScrollOffset: _saved.offset,
      keepScrollOffset: false,
    )..addListener(() => _saved.offset = _scroll.offset);
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  void _changed() {
    _debounce?.cancel();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _saved.offset = 0;
    _saved.loaded = 0;
    setState(() {
      _saved.query = _query.text;
      _hits.clear();
      _next = null;
      _failed = false;
      _debounce = _query.text.trim().isEmpty
          ? null
          : Timer(const Duration(milliseconds: 220), _load);
    });
  }

  void _load({bool append = false}) {
    setState(() {
      _debounce = null;
      try {
        final page = widget.store.searchMessages(
          widget.partnerId,
          _saved.query,
          role: _saved.role,
          sessionId: _saved.currentSessionOnly ? widget.sessionId : null,
          before: append ? _next : null,
          limit: !append && _saved.loaded > _pageSize
              ? _saved.loaded
              : _pageSize,
        );
        if (!append) _hits.clear();
        _hits.addAll(page.hits);
        _next = page.next;
        _saved.loaded = _hits.length;
        _failed = false;
      } catch (_) {
        _failed = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    child: SizedBox(
      width: 650,
      height: (MediaQuery.sizeOf(context).height - 64).clamp(0.0, 568.0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(LucideIcons.listFilter, color: lavender, size: 23),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    '搜索聊天',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(LucideIcons.x),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _query,
              autofocus: true,
              onChanged: (_) => _changed(),
              decoration: InputDecoration(
                hintText: '输入关键词',
                prefixIcon: const Icon(LucideIcons.search, size: 20),
                isDense: true,
                fillColor: rail,
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除关键词',
                        onPressed: () {
                          _query.clear();
                          _changed();
                        },
                        icon: const Icon(LucideIcons.x),
                      ),
              ),
            ),
            const SizedBox(height: 7),
            Wrap(
              spacing: 6,
              runSpacing: 1,
              children: [
                for (final (role, label) in [
                  (null, '全部角色'),
                  ('user', '仅自己'),
                  ('assistant', '仅伙伴'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _saved.role == role,
                    selectedColor: leaf,
                    backgroundColor: Colors.transparent,
                    side: BorderSide.none,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      _saved.role = role;
                      _changed();
                    },
                  ),
                FilterChip(
                  label: const Text('仅当前会话'),
                  selected: _saved.currentSessionOnly,
                  backgroundColor: Colors.transparent,
                  selectedColor: leaf,
                  side: BorderSide.none,
                  visualDensity: VisualDensity.compact,
                  onSelected: widget.sessionId == null
                      ? null
                      : (selected) {
                          _saved.currentSessionOnly = selected;
                          _changed();
                        },
                ),
              ],
            ),
            const SizedBox(height: 7),
            Expanded(child: _results(context)),
          ],
        ),
      ),
    ),
  );

  Widget _results(BuildContext context) {
    if (_failed) {
      return Center(
        child: TextButton.icon(
          onPressed: () => _load(append: _hits.isNotEmpty),
          icon: const Icon(LucideIcons.refreshCw),
          label: const Text('搜索失败，重试'),
        ),
      );
    }
    if (_query.text.trim().isEmpty || _debounce != null || _hits.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            _query.text.trim().isEmpty
                ? '搜索范围仅限当前伙伴的会话'
                : _debounce != null
                ? '正在查找…'
                : '没有找到匹配的消息',
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted),
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      itemExtent: MediaQuery.textScalerOf(context).scale(64) + 22,
      itemCount: _hits.length + (_next == null ? 0 : 1),
      itemBuilder: (_, index) {
        if (index == _hits.length) {
          return Center(
            child: TextButton(
              onPressed: () => _load(append: true),
              child: const Text('加载更多'),
            ),
          );
        }
        final hit = _hits[index];
        final role = hit['role'] == 'user' ? '自己' : '伙伴';
        return Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Material(
            color: cardGlass,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: hairline),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.pop(context, (
                session: hit['session_id'] as int,
                message: hit['id'] as int,
              )),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Icon(
                      hit['role'] == 'user'
                          ? LucideIcons.userRound
                          : LucideIcons.messagesSquare,
                      color: hit['role'] == 'user' ? accent : lavender,
                      size: 17,
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '$role · ${displayTime(hit['created'] as int)} · ${hit['title'] ?? '新会话'}',
                            style: caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: hit['before_match'] as String),
                                TextSpan(
                                  text: hit['matched'] as String,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: lavender,
                                    backgroundColor: Color(0x24D5BCFF),
                                  ),
                                ),
                                TextSpan(text: hit['after_match'] as String),
                              ],
                            ),
                            style: bodyText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(
                      LucideIcons.arrowUpRight,
                      color: muted,
                      size: 15,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
