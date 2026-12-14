import 'dart:async';

import 'package:file_selector/file_selector.dart';

import 'local_files.dart';
import 'bridge.dart';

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
  Future<void> _grantSite() async {
    String? origin, error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('授权 HTTPS 网站'),
          content: SizedBox(
            width: 430,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '授权覆盖该网站的所有路径，不含其他子域。跟随系统的伙伴可在你启动受控浏览器后使用，授权持续至撤销。',
                  style: caption,
                ),
                const SizedBox(height: 14),
                TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'https://example.com',
                    errorText: error,
                    errorMaxLines: 3,
                  ),
                  onChanged: (v) => refresh(() {
                    try {
                      origin = siteOrigin(v.trim());
                      error = null;
                    } on DeviceFailure catch (e) {
                      origin = null;
                      error = e.message;
                    }
                  }),
                ),
                if (origin != null) Text('仅限 $origin', style: bodyText),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: origin == null
                  ? null
                  : () {
                      if (mounted &&
                          runtime.enabled &&
                          runtime.allowed(Capability.browser)) {
                        setState(
                          () => runtime.setScope(
                            Capability.browser,
                            origin!,
                            true,
                          ),
                        );
                      }
                      Navigator.pop(ctx);
                    },
              child: const Text('确认授权'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _grantApp() async {
    final host = DeviceHost();
    try {
      final data = await host.request({'op': 'windows'});
      if (!mounted) return;
      final options = (data['windows'] as List).cast<Map<String, dynamic>>();
      final app = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => FormDialog(
          title: '选择正在运行的应用',
          body: Column(
            children: [
              const Text('仅选择可信应用。敏感、提权、终端和浏览器窗口会被排除。', style: caption),
              if (options.isEmpty) const Text('请先打开普通应用，再重新选择。'),
              for (final opt in options)
                ListTile(
                  title: Text(opt['title']),
                  subtitle: Text(opt['file']),
                  onTap: () => Navigator.pop(ctx, opt),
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
      if (app == null ||
          !mounted ||
          !await confirmAction(
            context,
            '允许协助此应用？',
            '${app["file"]}\n\n授权持续到手动撤销或程序文件变更。使用时还需选择具体窗口，点击和输入逐次批准。',
            action: '授权',
          )) {
        return;
      }
      final check = DeviceHost();
      try {
        final result = await check.request({...app, 'op': 'grant'});
        if (mounted && runtime.enabled && runtime.allowed(Capability.desktop)) {
          setState(() {
            runtime.setScope(
              Capability.desktop,
              app['file'],
              true,
              fingerprint: result['hash'],
            );
            _feedback = null;
          });
        }
      } finally {
        check.close();
      }
    } catch (e) {
      if (mounted) setState(() => _feedback = e.toString());
    } finally {
      host.close();
    }
  }

  Future<void> _grant(String scope) async {
    try {
      final folder = await getDirectoryPath(confirmButtonText: '选择授权目录');
      if (!mounted || folder == null) return;
      if (!await confirmAction(
            context,
            '授权${taskScopes[scope]}？',
            '$folder\n\n${scope == "files" ? "仅可列出、搜索和读取普通文本。" : "仅授权此 Git 模板，每次运行会再次请求批准。仅选择可信本地项目。"}\n跟随系统的伙伴可在你选择本轮工具后使用。结果会发送给对应模型。授权持续到手动撤销。',
            action: '确认授权',
          ) ||
          !mounted) {
        return;
      }
      setState(() {
        runtime.authorize(folder, scope);
        _feedback = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _feedback = error is LocalFailure
              ? error.message
              : '授权失败，请选择普通本地文件夹。',
        );
      }
    }
  }

  Future<void> _mode(int id, PermissionMode mode) async {
    if (mode == runtime.mode(id)) return;
    if (mode == PermissionMode.full) {
      if (!await confirmAction(
            context,
            '启用完整权限？',
            '低风险操作不再逐次询问。伙伴仍受系统开关和单独禁用项约束。执行命令、修改、点击和分享资料均需确认。',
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (id == null) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '允许电脑能力',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(summary, style: caption),
            value: runtime.enabled,
            onChanged: (v) => setState(() => runtime.setEnabled(v)),
          ),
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
                  onPressed: () => setState(() => runtime.setEnabled(false)),
                  icon: const Icon(LucideIcons.circleStop, size: 17),
                  label: const Text('停止全部操作'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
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
          const SizedBox(height: 8),
          Text(mode!.description, style: bodyText),
          const SizedBox(height: 6),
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
        const SizedBox(height: 14),
        const Text(
          '从聊天输入框下方选择工具。屏幕和麦克风只在你操作时启动。伙伴执行 PowerShell 前会显示完整命令，命令可访问当前 Windows 账号的资源。',
          style: caption,
        ),
        const SizedBox(height: 16),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          leading: const Icon(
            LucideIcons.slidersHorizontal,
            color: accent,
            size: 19,
          ),
          title: Text(id == null ? '高级权限设置' : '单独限制能力'),
          subtitle: Text(
            id == null ? '开关、常用目录、应用与网站' : '未限制的能力跟随系统设置',
            style: caption,
          ),
          children: [
            for (final c in Capability.values) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  capabilityIcons[c.index],
                  color: accent,
                  size: 20,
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
                  if (runtime.enabled && runtime.allowed(c))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: c == Capability.browser
                            ? _grantSite
                            : _grantApp,
                        icon: const Icon(LucideIcons.plus, size: 16),
                        label: Text(
                          c == Capability.browser ? '授权网站' : '授权运行中的应用',
                        ),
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
                  if (runtime.allowed(c))
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final key in taskScopes.keys.where(
                          (v) => (v == 'files') == (c == Capability.files),
                        ))
                          OutlinedButton.icon(
                            onPressed: () => _grant(key),
                            icon: const Icon(LucideIcons.plus, size: 16),
                            label: Text(
                              key == 'files'
                                  ? '授权只读目录'
                                  : '授权 ${taskScopes[key]}',
                            ),
                          ),
                      ],
                    ),
                ],
              ],
              const Divider(height: 1),
            ],
            if (id == null && _feedback != null)
              Text(_feedback!, style: caption),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          leading: const Icon(LucideIcons.history, size: 19, color: accent),
          title: const Text('近期操作'),
          subtitle: Text(
            runs.isEmpty
                ? '暂无记录'
                : '${runs.first["action"]} · ${runs.first["decision"]}',
            style: caption,
          ),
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
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          leading: const Icon(LucideIcons.flaskConical, size: 19, color: muted),
          title: const Text('权限演练', style: caption),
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
              const SizedBox(height: 18),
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
                decoration: BoxDecoration(
                  color: const Color(0xFF07162A),
                  borderRadius: BorderRadius.circular(12),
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
          Text(
            '选择后发送当前问题。仅本轮可读取所选目录，结果会发给当前模型。常用目录和 Git 模板可在高级权限设置中保存。',
            style: caption,
          ),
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
