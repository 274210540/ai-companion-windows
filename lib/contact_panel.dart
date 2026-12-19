import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'forms.dart';
import 'store.dart';
import 'theme.dart';

class ContactPanel extends StatefulWidget {
  const ContactPanel(this.store, {super.key, this.open, this.change});
  final Store store;
  final void Function(Record)? open;
  final VoidCallback? change;
  @override
  State<ContactPanel> createState() => _ContactPanelState();
}

class _ContactPanelState extends State<ContactPanel> {
  Store get db => widget.store;
  late final Timer _refresh;
  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh.cancel();
    super.dispose();
  }

  int tab = 0;
  String? feedback;
  void changed() {
    widget.change?.call();
    if (mounted) setState(() {});
  }

  void set(String key, int v) {
    db.option(key, v);
    changed();
  }

  Future<void> edit([Record? row]) async {
    if (db.partners().isEmpty) {
      setState(() => feedback = '创建伙伴后即可设置提醒。');
      return;
    }
    if (await editContactRule(context, db, row) == true && mounted) {
      tab = 0;
      feedback = '已保存。到期时将检查总开关、类别、暂停状态和免打扰。';
      changed();
    }
  }

  Future<void> chooseClock(String key) async {
    final minutes = db.contactOptions[key]!;
    final clock = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
    );
    if (clock != null && mounted) set(key, clock.hour * 60 + clock.minute);
  }

  Widget box(List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(14),
    decoration: glassCard(),
    child: Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final cfg = db.contactOptions,
        now = DateTime.now(),
        rules = db.rules,
        items = db.inbox;
    final pause =
        cfg['pause'] == 1 || cfg['until']! > now.millisecondsSinceEpoch;
    final pending = rules.where((r) => r['state'] == 'pending').length;
    Widget toggle(String k, String title, [String? hint]) => Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: bodyText),
        subtitle: hint == null ? null : Text(hint, style: caption),
        value: cfg[k] == 1,
        onChanged: (v) async {
          if (v &&
              (k == 'compose' || k == 'tray') &&
              !await confirmAction(context, title, hint!, action: '开启')) {
            return;
          }
          if (mounted) set(k, v ? 1 : 0);
        },
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(panelRadius),
            border: Border.all(color: hairlineStrong),
            image: const DecorationImage(
              image: starfall,
              fit: BoxFit.cover,
              colorFilter: ColorFilter.mode(
                Color(0xaa05122b),
                BlendMode.srcOver,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              editorialEyebrow(
                cfg['enabled'] != 1
                    ? '主动陪伴 · 已关闭'
                    : pause
                    ? '主动陪伴 · 已暂停'
                    : '主动陪伴 · 运行中',
                color: cfg['enabled'] == 1 && !pause ? accent : muted,
                dot: true,
              ),
              const SizedBox(height: 4),
              toggle(
                'enabled',
                '允许主动消息',
                cfg['enabled'] != 1
                    ? '已关闭 · 保留所有规则'
                    : pause
                    ? '已暂停'
                    : db.quiet(now, cfg)
                    ? '当前处于免打扰时段'
                    : '调度已开启 · 使用本机时间',
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed: () => edit(),
                    icon: const Icon(LucideIcons.plus, size: 16),
                    label: const Text('新增提醒'),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      db.option('until', 0);
                      set('pause', pause ? 0 : 1);
                    },
                    child: Text(pause ? '恢复主动消息' : '暂停全部'),
                  ),
                  TextButton(
                    onPressed: () => set(
                      'until',
                      DateTime(
                        now.year,
                        now.month,
                        now.day + 1,
                      ).millisecondsSinceEpoch,
                    ),
                    child: const Text('今天不再提醒'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          children: [
            for (final (i, label) in [
              '计划${pending > 0 ? " · $pending 待确认" : ""}',
              '收件箱 · ${db.unread}',
              '通知与频率',
            ].indexed)
              ChoiceChip(
                label: Text(label),
                selected: i == tab,
                showCheckmark: false,
                onSelected: (_) => setState(() {
                  tab = i;
                  feedback = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (feedback != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(feedback!, style: caption),
          ),
        if (tab == 0) ...[
          if (db.mutedTopics.isNotEmpty)
            box([
              editorialEyebrow('已静音话题', color: muted, dot: true),
              const SizedBox(height: 8),
              for (final mute in db.mutedTopics)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      const Icon(LucideIcons.bellOff, size: 15, color: muted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${mute["name"]} · 不再追问${mute["topic"]}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: bodyText.copyWith(fontSize: 13.5),
                        ),
                      ),
                      TextButton(
                        style: microPillStyle(),
                        onPressed: () => setState(
                          () => db.unmuteTopic(
                            mute['partner_id'] as int,
                            mute['topic'] as String,
                          ),
                        ),
                        child: const Text('取消静音'),
                      ),
                    ],
                  ),
                ),
            ]),
          if (rules.isEmpty)
            box([
              const Text('下一次见面，由你来定', style: bodyText),
              const SizedBox(height: 6),
              const Text(
                '开启总开关后，可在聊天中输入“明天上午 9 点提醒我交作业”。时间不明确的请求会放在这里等你确认。',
                style: caption,
              ),
            ]),
          for (final r in rules)
            box([
              Text(
                '${r["name"]}   ·   ${contactLabels[r["kind"]]}   ·   ${r["state"] == "pending"
                    ? "待确认"
                    : r["state"] == "paused"
                    ? "已暂停"
                    : cfg[r["kind"]] != 1
                    ? "类别已关闭"
                    : db.silenced(r["partner_id"] as int)
                    ? "伙伴已暂停"
                    : "已安排"}',
                style: const TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(r['body'] as String, style: bodyText),
              Text(
                '${r["state"] == "pending" ? "建议时间  " : ""}${localLabel(r["due"] as int)}   ·   ${r["period"] == 7
                    ? "每周"
                    : r["period"] == 1
                    ? "每天"
                    : "单次"}   ·   ${r["origin"]}',
                style: caption,
              ),
              Wrap(
                spacing: 6,
                children: [
                  TextButton(
                    onPressed: () => edit(r),
                    child: Text(r['state'] == 'pending' ? '核对并确认' : '编辑计划'),
                  ),
                  if (r['state'] != 'pending')
                    TextButton(
                      onPressed: () {
                        db.stateOfRule(r['id'] as int, r['state'] == 'paused');
                        changed();
                      },
                      child: Text(r['state'] == 'paused' ? '继续' : '暂停'),
                    ),
                  TextButton(
                    onPressed: () async {
                      if (await confirmAction(
                            context,
                            '删除此计划？',
                            '已送达的聊天消息保留。',
                            action: '删除',
                          ) &&
                          mounted) {
                        db.removeRule(r['id'] as int);
                        changed();
                      }
                    },
                    child: const Text('删除计划'),
                  ),
                ],
              ),
            ]),
        ] else if (tab == 1) ...[
          if (items.isEmpty)
            box([const Text('暂无主动消息。送达后可在这里回看来源。', style: caption)]),
          for (final item in items)
            box([
              Text(
                '${item["seen"] == 0 ? "•  " : ""}${item["name"]}   ·   ${localLabel(item["delivered"] as int)}',
                style: const TextStyle(color: accent),
              ),
              const SizedBox(height: 7),
              Text(item['body'] as String, style: bodyText),
              Text(item['reason'] as String, style: caption),
              Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.open?.call(item);
                    },
                    child: const Text('去回复'),
                  ),
                  if (item['rule_id'] != null)
                    TextButton(
                      onPressed: () {
                        try {
                          db.snooze(item['message_id'] as int, DateTime.now());
                          feedback = '已延后 10 分钟，受定时提醒开关控制。';
                        } catch (_) {
                          feedback = '无法延后，请检查原提醒。';
                        }
                        changed();
                      },
                      child: const Text('稍后提醒'),
                    ),
                  TextButton(
                    onPressed: () => set(item['kind'] as String, 0),
                    child: const Text('关闭此类'),
                  ),
                  TextButton(
                    onPressed: () {
                      final id = item['partner_id'] as int;
                      db.silence(id, !db.silenced(id));
                      changed();
                    },
                    child: Text(
                      db.silenced(item['partner_id'] as int)
                          ? '恢复该伙伴'
                          : '暂停该伙伴',
                    ),
                  ),
                ],
              ),
            ]),
        ] else ...[
          box([
            toggle('quiet', '免打扰', '免打扰期间不推送。结束后补发到期提醒。起止相同表示全天。'),
            Wrap(
              spacing: 12,
              children: [
                for (final key in ['start', 'end'])
                  OutlinedButton(
                    onPressed: () => chooseClock(key),
                    child: Text(
                      '${key == "start" ? "从" : "至"}  ${clockLabel(cfg[key]!)}',
                    ),
                  ),
              ],
            ),
          ]),
          GlassAccordion(
            index: '01',
            icon: LucideIcons.sparkles,
            title: '主动联系类型与润色',
            subtitle: '按类别开关提醒、关心与模型润色',
            children: [
              for (final k in contactLabels.keys)
                toggle(k, contactLabels[k]!, switch (k) {
                  'follow' => '从约定和目标中生成建议，确认后才发送。',
                  'task' => '文件或 Git 任务完成、失败时告知结果。',
                  _ => null,
                }),
              toggle(
                'compose',
                '使用伙伴模型润色',
                '问候、回顾和后续关心到期时，会额外发送伙伴人设和约定主题给当前模型，可能产生费用。失败时使用本地文案。',
              ),
            ],
          ),
          GlassAccordion(
            index: '02',
            icon: LucideIcons.gauge,
            title: '限频细则',
            subtitle: '每日上限 ${cfg["limit"]} 条 · 最小间隔 ${cfg["gap"]} 小时',
            children: [
              const Text(
                '非紧急消息限频 · 连续两次未读后，间隔至少 48 小时。明确提醒不占用关心额度。',
                style: caption,
              ),
              const SizedBox(height: 6),
              for (final k in ['limit', 'gap'])
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        k == 'limit'
                            ? '每日上限  ${cfg[k]} 条'
                            : '最小间隔  ${cfg[k]} 小时',
                      ),
                    ),
                    IconButton(
                      tooltip: '减少',
                      onPressed: cfg[k]! > (k == 'limit' ? 1 : 0)
                          ? () => set(k, cfg[k]! - 1)
                          : null,
                      icon: const Icon(LucideIcons.minus),
                    ),
                    IconButton(
                      tooltip: '增加',
                      onPressed: cfg[k]! < (k == 'limit' ? 10 : 24)
                          ? () => set(k, cfg[k]! + 1)
                          : null,
                      icon: const Icon(LucideIcons.plus),
                    ),
                  ],
                ),
            ],
          ),
          GlassAccordion(
            index: '03',
            icon: LucideIcons.bellRing,
            title: '通知与托盘',
            subtitle:
                '${cfg["notify"] == 1 ? "通知已开启" : "通知已关闭"} · ${cfg["tray"] == 1 ? "托盘驻留已开启" : "关闭即退出"}',
            children: [
              toggle('notify', 'Windows 通知', '正在与该伙伴聊天时不弹窗。系统通知设置也会影响显示。'),
              toggle('preview', '在通知中显示正文', '默认隐藏正文。'),
              toggle(
                'tray',
                '关闭窗口后继续运行',
                '关闭窗口后保留托盘图标，继续调度。右键托盘可暂停或完全退出。退出后停止调度。',
              ),
            ],
          ),
          GlassAccordion(
            index: '04',
            icon: LucideIcons.users,
            title: '允许主动联系的伙伴',
            subtitle: '按伙伴单独暂停或恢复主动消息',
            children: [
              for (final partner in db.partners())
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(partner['name'] as String),
                  value: !db.silenced(partner['id'] as int),
                  onChanged: (v) {
                    db.silence(partner['id'] as int, !v);
                    changed();
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }
}

Future<bool?> editContactRule(BuildContext context, Store db, Record? row) =>
    showDialog<bool>(context: context, builder: (_) => _RuleEditor(db, row));

class _RuleEditor extends StatefulWidget {
  const _RuleEditor(this.db, this.row);
  final Store db;
  final Record? row;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  late int partner =
      widget.row?['partner_id'] as int? ??
      widget.db.partners().first['id'] as int;
  late String kind = widget.row?['kind'] as String? ?? 'remind';
  late String body = widget.row?['body'] as String? ?? '';
  late int repeat = widget.row?['period'] as int? ?? 0;
  late DateTime due = widget.row == null
      ? DateTime.now().add(const Duration(minutes: 10))
      : DateTime.fromMillisecondsSinceEpoch(widget.row!['due'] as int);
  String? error;
  void save() {
    final db = widget.db;
    final time = DateTime(due.year, due.month, due.day, due.hour, due.minute);
    if (!time.isAfter(DateTime.now())) {
      setState(() => error = '请选择未来的日期和时间。');
      return;
    }
    if (body.trim().isEmpty || credentialText.hasMatch(body)) {
      setState(() => error = '请填写提醒内容，不要包含密钥或凭据。');
      return;
    }
    try {
      final session =
          widget.row?['session_id'] as int? ??
          db.sessions(partner).firstOrNull?['id'] as int? ??
          db.newSession(partner);
      db.schedule(
        partner,
        session,
        kind,
        body,
        time,
        period: repeat,
        replace: widget.row?['id'] as int?,
        origin: widget.row?['state'] == 'pending' ? '确认的对话建议' : '手动设置',
      );
      Navigator.pop(context, true);
    } catch (e) {
      setState(
        () => error = e is ArgumentError ? e.message.toString() : '保存失败，请检查会话。',
      );
    }
  }

  @override
  Widget build(BuildContext context) => FormDialog(
    title: widget.row == null ? '新增提醒' : '核对提醒',
    titleIcon: LucideIcons.bell,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<int>(
          initialValue: partner,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '联系你的伙伴'),
          items: [
            for (final p in widget.db.partners())
              DropdownMenuItem(
                value: p['id'] as int,
                child: Text(p['name'] as String),
              ),
          ],
          onChanged: widget.row == null
              ? (v) => setState(() => partner = v!)
              : null,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: kind,
          decoration: const InputDecoration(labelText: '类型'),
          items: [
            for (final k in contactLabels.keys)
              if (k != 'task' || kind == 'task')
                DropdownMenuItem(value: k, child: Text(contactLabels[k]!)),
          ],
          onChanged: (v) => setState(() => kind = v!),
        ),
        const SizedBox(height: 12),
        TextFormField(
          initialValue: body,
          onChanged: (v) => body = v,
          minLines: 2,
          maxLines: 4,
          maxLength: 400,
          decoration: const InputDecoration(labelText: '提醒内容或约定主题'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(LucideIcons.calendar, size: 17),
              label: Text(
                localLabel(due.millisecondsSinceEpoch).split(' ').first,
              ),
              onPressed: () async {
                final now = DateTime.now();
                final day = await showDatePicker(
                  context: context,
                  initialDate: due.isBefore(now) ? now : due,
                  firstDate: now,
                  lastDate: DateTime(now.year + 100, 12, 31),
                );
                if (day != null && mounted) {
                  setState(
                    () => due = DateTime(
                      day.year,
                      day.month,
                      day.day,
                      due.hour,
                      due.minute,
                    ),
                  );
                }
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(LucideIcons.clock, size: 17),
              label: Text(clockLabel(due.hour * 60 + due.minute)),
              onPressed: () async {
                final clock = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay.fromDateTime(due),
                );
                if (clock != null && mounted) {
                  setState(
                    () => due = DateTime(
                      due.year,
                      due.month,
                      due.day,
                      clock.hour,
                      clock.minute,
                    ),
                  );
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final e in const {0: '单次', 1: '每天', 7: '每周'}.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: repeat == e.key,
                onSelected: (_) => setState(() => repeat = e.key),
              ),
          ],
        ),
        if (widget.db.contactOptions[kind] != 1 ||
            widget.db.contactOptions['enabled'] != 1)
          const Text('请在主动消息中开启总开关和对应类型。关闭期间仅保存计划。', style: caption),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: save, child: const Text('确认保存')),
    ],
  );
}
