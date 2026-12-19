import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'store.dart';
import 'forms.dart';
import 'theme.dart';

class QueueDialog extends StatefulWidget {
  const QueueDialog(this.store, this.session, this.partner, {super.key});
  final Store store;
  final int session, partner;
  @override
  State<QueueDialog> createState() => _QueueDialogState();
}

class _QueueDialogState extends State<QueueDialog> {
  Store get store => widget.store;
  int get session => widget.session;
  int? editing;
  final controller = TextEditingController();
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void update(void Function() action) {
    try {
      action();
      setState(() {
        editing = null;
        error = null;
      });
    } catch (e) {
      setState(
        () => error = e is ArgumentError
            ? e.message.toString()
            : '队列状态有变化，请重新打开。',
      );
    }
  }

  Future<void> toggle() async {
    if (!store.paused(session)) {
      update(() => store.pause(session, true));
      return;
    }
    final model = store.partner(widget.partner)?['model_id'] as int?;
    final current = model == null ? null : store.model(model);
    if (current == null) {
      setState(() => error = '请先在聊天顶部选择可用的模型。');
      return;
    }
    if (store.waiting(session).any((m) => m['model_id'] != model)) {
      final yes = await confirmAction(
        context,
        '将队列发送到当前模型？',
        '等待中的消息会按顺序发给 ${current["name"]} · ${current["model"]}。请确认允许更换接收方。',
        action: '更换并继续',
      );
      if (!mounted || !yes) return;
    }
    update(() => store.resume(session, model!));
    if (error == null && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final rows = store.waiting(session);
    final paused = store.paused(session);
    return FormDialog(
      title: '发送队列 · ${rows.length}',
      titleIcon: LucideIcons.listOrdered,
      width: 660,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            paused ? '队列已暂停。点击继续后才会发送。' : '整理队列期间暂停取出新消息。关闭后按顺序发送。',
            style: caption,
          ),
          const SizedBox(height: 14),
          if (rows.isEmpty) const Text('没有等待发送的消息。'),
          for (final (index, row) in rows.indexed)
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: glassCard(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${index + 1}   ·   ${paused ? "已暂停" : "等待发送"}',
                          style: caption.copyWith(
                            color: paused ? warmGold : accent,
                          ),
                        ),
                      ),
                      if (editing == null) ...[
                        IconButton(
                          tooltip: '上移',
                          onPressed: index == 0
                              ? null
                              : () => update(
                                  () => store.moveWaiting(
                                    session,
                                    row['id'] as int,
                                    -1,
                                  ),
                                ),
                          icon: const Icon(LucideIcons.arrowUp, size: 16),
                        ),
                        IconButton(
                          tooltip: '下移',
                          onPressed: index == rows.length - 1
                              ? null
                              : () => update(
                                  () => store.moveWaiting(
                                    session,
                                    row['id'] as int,
                                    1,
                                  ),
                                ),
                          icon: const Icon(LucideIcons.arrowDown, size: 16),
                        ),
                        IconButton(
                          tooltip: '编辑队列消息',
                          onPressed: () => setState(() {
                            editing = row['id'] as int;
                            controller.text = row['body'] as String;
                          }),
                          icon: const Icon(LucideIcons.pencil, size: 16),
                        ),
                        IconButton(
                          tooltip: '移出队列',
                          onPressed: () => update(
                            () => store.removeWaiting(
                              session,
                              id: row['id'] as int,
                            ),
                          ),
                          icon: const Icon(LucideIcons.trash2, size: 16),
                        ),
                      ],
                    ],
                  ),
                  if (editing == row['id']) ...[
                    TextField(
                      controller: controller,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 6,
                      decoration: const InputDecoration(labelText: '待发送内容'),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => setState(() => editing = null),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () => update(
                            () => store.editWaiting(
                              session,
                              editing!,
                              controller.text,
                            ),
                          ),
                          child: const Text('保存修改'),
                        ),
                      ],
                    ),
                  ] else ...[
                    if (row['quote_excerpt'] case final String quote)
                      Text(
                        '引用 · $quote',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption,
                      ),
                    SelectableText(row['body'] as String, style: bodyText),
                  ],
                ],
              ),
            ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      locked: editing != null,
      actions: [
        if (rows.isNotEmpty && editing == null) ...[
          TextButton(
            onPressed: () async {
              if (await confirmAction(
                    context,
                    '清空队列？',
                    '等待发送的内容将被移除，已发出的消息不变。',
                    action: '清空',
                  ) &&
                  mounted) {
                update(() => store.removeWaiting(session));
              }
            },
            child: const Text('清空队列'),
          ),
          OutlinedButton(
            onPressed: toggle,
            child: Text(paused ? '继续发送' : '暂停队列'),
          ),
        ],
        FilledButton(
          onPressed: editing != null ? null : () => Navigator.pop(context),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
