import 'dart:async';

import 'package:file_selector/file_selector.dart';

import 'local_files.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'forms.dart';
import 'memory.dart';
import 'store.dart';
import 'theme.dart';

const capabilityIcons = [
  LucideIcons.folder,
  LucideIcons.terminal,
  LucideIcons.monitor,
  LucideIcons.mouse,
  LucideIcons.globe,
  LucideIcons.mic,
];

class AccessPanel extends StatefulWidget {
  const AccessPanel(this.store, {this.partner, super.key});
  final Store store;
  final int? partner;
  @override
  State<AccessPanel> createState() => _AccessPanelState();
}

class _AccessPanelState extends State<AccessPanel> {
  ToolRuntime get runtime => widget.store.tools;
  DemoTool _action = DemoTool.read;
  bool _running = false;
  String? _feedback;
  Future<void> _mode(int id, PermissionMode mode) async {
    if (mode == runtime.mode(id)) return;
    if (mode == PermissionMode.full) {
      if (!await confirmAction(
            context,
            '启用完整权限？',
            '低风险操作不再逐次询问。伙伴仍受系统开关和单独禁用项约束。明确请求的只读文件和 Git 摘要会发给当前模型。PowerShell、修改、点击和分享屏幕仍需确认。',
            action: '确认启用',
          ) ||
          !mounted) {
        return;
      }
    }
    setState(() => runtime.setPartner(id, mode, runtime.blocked(id)));
  }

  Future<bool> _ask(Approval request, Future<ToolResult> stop) => approveLocal(
    context,
    widget.store,
    request.partner,
    '${request.action.title}  /  P${request.action.risk}\n目标 · 内置示例',
    '仅模拟演练，不访问电脑数据',
    stop,
  );
  Future<void> _run(int id) async {
    setState(() {
      _running = true;
      _feedback = null;
    });
    try {
      final result = await runtime.simulate(
        partner: id,
        tool: _action.name,
        target: 'sample',
        approve: _ask,
        userStarted: true,
        latency: const Duration(seconds: 2),
      );
      if (mounted) {
        final detail =
            result == ToolResult.completed &&
                _action.capability == Capability.files
            ? ' · ${runtime.sample(id)}'
            : '';
        setState(() => _feedback = '${_action.title} · ${result.title}$detail');
      }
    } catch (_) {
      if (mounted) setState(() => _feedback = '无法执行演练，请检查本地存储。');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  void dispose() {
    if (_running) runtime.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.partner;
    final mode = id == null ? null : runtime.mode(id);
    final blocked = id == null ? <String>{} : runtime.blocked(id);
    final runs = runtime.runs(partner: id);
    final count = Capability.values
        .where((c) => runtime.allowed(c) && !blocked.contains(c.name))
        .length;
    final all = count == Capability.values.length;
    final summary = !runtime.enabled
        ? '电脑能力已暂停'
        : all
        ? '已开启全部 $count 项能力'
        : '已开启 $count / ${Capability.values.length} 项能力';
    final pal = CompanionPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(panelRadius),
            border: Border.all(color: pal.hairlineStrong),
            image: id == null && pal.isDark
                ? const DecorationImage(
                    image: starfall,
                    fit: BoxFit.cover,
                    alignment: Alignment(.3, -.2),
                    opacity: .42,
                  )
                : null,
            gradient: id == null && !pal.isDark
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      pal.ambientOrbA.withValues(alpha: 0.45),
                      pal.ambientOrbB.withValues(alpha: 0.30),
                      pal.cardGlass,
                    ],
                  )
                : null,
            color: id == null
                ? (pal.isDark ? pal.canvas : null)
                : pal.cardGlass,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                editorialEyebrow(
                  id == null ? '电脑能力总控' : '伙伴能力审批',
                  color: runtime.enabled ? pal.accent : pal.muted,
                  dot: true,
                ),
                const SizedBox(height: 6),
                if (id == null) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '允许电脑能力',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: pal.ink,
                      ),
                    ),
                    subtitle: Text(summary, style: captionStyle(context)),
                    value: runtime.enabled,
                    onChanged: (v) => setState(() => runtime.setEnabled(v)),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (!all || !runtime.enabled)
                        FilledButton.icon(
                          onPressed: () => setState(runtime.enableAll),
                          icon: const Icon(LucideIcons.check, size: 17),
                          label: const Text('全部开启'),
                        ),
                      if (runtime.enabled)
                        OutlinedButton.icon(
                          onPressed: () =>
                              setState(() => runtime.setEnabled(false)),
                          icon: const Icon(LucideIcons.circleStop, size: 17),
                          label: const Text('停止全部操作'),
                          style: dangerStyle,
                        ),
                    ],
                  ),
                ] else ...[
                  const Text('审批方式', style: caption),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final option in PermissionMode.values)
                        ChoiceChip(
                          label: Text(option.title),
                          selected: mode == option,
                          onSelected: (_) => _mode(id, option),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(mode!.description, style: bodyText),
                  const SizedBox(height: 4),
                  Text(summary, style: caption),
                  if (blocked.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () =>
                            setState(() => runtime.setPartner(id, mode, {})),
                        child: const Text('全部跟随系统'),
                      ),
                    ),
                ],
                const SizedBox(height: 10),
                const Text(
                  '直接说「看看桌面上有什么」或给出路径。只读结果会发给当前模型。PowerShell 执行前会显示命令，截图和录音由你启动。',
                  style: caption,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        GlassAccordion(
          index: '01',
          icon: LucideIcons.slidersHorizontal,
          title: id == null ? '高级权限设置' : '单独限制能力',
          subtitle: id == null ? '单能力开关与历史授权撤销' : '未限制的能力跟随系统设置',
          children: [
            for (final c in Capability.values) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  capabilityIcons[c.index],
                  color: accent,
                  size: 19,
                ),
                title: Text(c.title),
                subtitle: Text(
                  id == null
                      ? c.detail
                      : '${blocked.contains(c.name) ? "对此伙伴关闭" : "跟随系统"} · ${runtime.enabled && runtime.allowed(c) ? "系统已开启" : "系统未开启"}',
                  style: caption,
                ),
                value: id == null
                    ? runtime.allowed(c)
                    : !blocked.contains(c.name),
                onChanged: (v) => setState(() {
                  if (id == null) {
                    runtime.configure(
                      c,
                      on: v,
                      demoScope: v && runtime.scoped(c),
                    );
                  } else {
                    if (v) {
                      blocked.remove(c.name);
                    } else {
                      blocked.add(c.name);
                    }
                    runtime.setPartner(id, mode!, blocked);
                  }
                }),
              ),
              if (id == null) ...[
                if (c == Capability.screen && runtime.allowed(c))
                  CheckboxListTile(
                    value: runtime.scopes(c).isNotEmpty,
                    title: const Text('允许逐次确认后附带截图', style: bodyText),
                    subtitle: const Text('默认只分享核对过的 OCR 文字。', style: caption),
                    onChanged: (v) =>
                        setState(() => runtime.setScope(c, 'image', v == true)),
                  ),
                if (c == Capability.desktop || c == Capability.browser) ...[
                  for (final item in runtime.scopes(c))
                    ListTile(
                      title: Text(item['target'] as String, style: caption),
                      trailing: TextButton(
                        onPressed: () => setState(
                          () => runtime.setScope(
                            c,
                            item['target'] as String,
                            false,
                          ),
                        ),
                        child: const Text('撤销'),
                      ),
                    ),
                ],
                if (c == Capability.files || c == Capability.commands) ...[
                  for (final item in runtime.resources.where(
                    (r) => (r['scope'] == 'files') == (c == Capability.files),
                  ))
                    ListTile(
                      leading: const Icon(LucideIcons.folder, size: 17),
                      title: Text(taskScopes[item['scope']]!),
                      subtitle: Text(item['root'] as String, style: caption),
                      trailing: TextButton(
                        onPressed: () =>
                            setState(() => runtime.revoke(item['id'] as int)),
                        child: const Text('撤销'),
                      ),
                    ),
                ],
              ],
              const Divider(height: 1),
            ],
            if (id == null && _feedback != null)
              Text(_feedback!, style: caption),
          ],
        ),
        GlassAccordion(
          index: '02',
          icon: LucideIcons.history,
          title: '近期操作',
          subtitle: runs.isEmpty
              ? '暂无记录'
              : '${runs.first["action"]} · ${runs.first["decision"]}',
          children: [
            const Text('仅记录结果，不保存命令原文和输出。', style: caption),
            for (final r in runs)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${r["action"]} · ${r["decision"]}'),
                subtitle: Text(
                  '${r["name"]}   ${displayTime(r["started"] as int)}   ${r["reason"]}',
                  style: caption,
                ),
              ),
          ],
        ),
        GlassAccordion(
          index: '03',
          icon: LucideIcons.flaskConical,
          title: '权限演练',
          subtitle: '内置示例模拟，不访问真实资源',
          children: [
            const Text('仅使用内置示例，不访问真实资源。', style: caption),
            if (id == null)
              for (final c in Capability.values)
                CheckboxListTile(
                  value: runtime.scoped(c),
                  title: Text(c.title),
                  onChanged: runtime.allowed(c)
                      ? (v) => setState(
                          () => runtime.configure(
                            c,
                            on: true,
                            demoScope: v == true,
                          ),
                        )
                      : null,
                ),
            if (id != null) ...[
              const SizedBox(height: 14),
              DropdownButtonFormField<DemoTool>(
                initialValue: _action,
                decoration: const InputDecoration(labelText: '模拟工具请求'),
                items: [
                  for (final action in DemoTool.values)
                    DropdownMenuItem(
                      value: action,
                      child: Text('P${action.risk} · ${action.title}'),
                    ),
                ],
                onChanged: _running
                    ? null
                    : (v) => setState(() => _action = v!),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _running ? runtime.cancel : () => _run(id),
                icon: Icon(_running ? LucideIcons.square : LucideIcons.play),
                label: Text(_running ? '停止演练' : '开始权限演练'),
              ),
              if (_feedback != null) Text(_feedback!, style: bodyText),
            ],
          ],
        ),
      ],
    );
  }
}

Future<void> showPartnerAccess(BuildContext context, Store store, int id) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => FormDialog(
        title: '${store.partner(id)?["name"]} · 能力权限',
        titleIcon: LucideIcons.shieldCheck,
        body: AccessPanel(store, partner: id),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('完成'),
          ),
        ],
      ),
    );
Future<bool> approveLocal(
  BuildContext context,
  Store store,
  int partner,
  String target,
  String impact,
  Future<ToolResult> stop,
) async {
  if (!context.mounted) return false;
  final nav = Navigator.of(context, rootNavigator: true);
  final who = store.partner(partner)?['name'];
  final route = DialogRoute<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('允许这一次操作？'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('伙伴 · $who', style: caption),
              const SizedBox(height: 8),
              Text(impact),
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: glassCard(
                  color: canvas,
                  radius: 12,
                  edge: hairlineStrong,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(
                    target,
                    style: bodyText,
                    textDirection: TextDirection.ltr,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text('60 秒内有效，仅限本次。', style: caption),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('拒绝'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('允许一次'),
        ),
      ],
    ),
  );
  unawaited(
    stop.then((_) {
      if (nav.mounted && route.isActive) nav.removeRoute(route);
    }),
  );
  return await nav.push(route) ?? false;
}

Future<LocalTask?> chooseTask(BuildContext context, Store store, int id) async {
  final runtime = store.tools;
  final options = [
    for (final r in runtime.resources) ?runtime.selectTask(id, r['id'] as int),
  ];
  return showDialog<LocalTask>(
    context: context,
    builder: (ctx) => FormDialog(
      title: '本轮使用电脑工具',
      titleIcon: LucideIcons.folder,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('也可直接在聊天里写明路径。手动选择只对本轮有效，读取结果会发给当前模型。', style: caption),
          if (runtime.enabledFor(id, Capability.files))
            ListTile(
              leading: const Icon(LucideIcons.folderOpen, color: accent),
              title: const Text('选择本次使用的目录'),
              subtitle: const Text('仅本次只读，不保存授权', style: caption),
              onTap: () async {
                final folder = await getDirectoryPath(
                  confirmButtonText: '选择并发送本轮问题',
                );
                if (!ctx.mounted || folder == null) return;
                try {
                  final task = runtime.selectFolderOnce(id, folder);
                  Navigator.pop(ctx, task);
                } on LocalFailure catch (e) {
                  await showDialog<void>(
                    context: ctx,
                    builder: (notice) => AlertDialog(
                      content: Text(e.message),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(notice),
                          child: const Text('知道了'),
                        ),
                      ],
                    ),
                  );
                }
              },
            )
          else if (options.isEmpty)
            const Text('文件访问已关闭或伙伴未授权。请检查权限和模型。'),
          for (final t in options)
            ListTile(
              leading: Icon(
                t.scope == 'files' ? LucideIcons.folder : LucideIcons.terminal,
              ),
              title: Text(taskScopes[t.scope]!),
              subtitle: Text(t.root),
              onTap: () => Navigator.pop(ctx, t),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ],
    ),
  );
}
