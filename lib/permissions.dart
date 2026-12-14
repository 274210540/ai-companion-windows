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
      final scope = Capability.values
          .where(
            (c) =>
                runtime.enabled &&
                runtime.allowed(c) &&
                runtime.scoped(c) &&
                !runtime.blocked(id).contains(c.name),
          )
          .map((c) => c.title)
          .join('、');
      if (!await confirmAction(
            context,
            '启用完整权限？',
            '当前演示范围 · ${scope.isEmpty ? "无" : scope}。模式持续至手动更改。仅在系统授权范围内免去低风险询问，修改及外部操作每次确认。\n长期授权（至撤销）\n${[for (final c in Capability.values)
              for (final scope in runtime.scopes(c)) "${c.title} · ${scope['target']}"].join("\n")}\n${runtime.resources.map((r) => "${taskScopes[r['scope']]} · ${r['root']}").join("\n")}',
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
            subtitle: const Text('总开关关闭时，普通聊天仍然可用。', style: caption),
            value: runtime.enabled,
            onChanged: (v) => setState(() => runtime.setEnabled(v)),
          ),
          OutlinedButton.icon(
            onPressed: () => setState(() => runtime.setEnabled(false)),
            icon: const Icon(LucideIcons.circleStop),
            label: const Text('立即停止所有电脑操作'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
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
          Text(
            '系统总开关${runtime.enabled ? "已开启" : "已关闭"} · 取消跟随可单独禁用能力',
            style: caption,
          ),
        ],
        const SizedBox(height: 16),
        const Text(
          '请在聊天输入框下方选择工具。授权仅限已选资源，权限演练仍使用内置示例。',
          style: TextStyle(color: accent, fontSize: 13, height: 1.55),
        ),
        const SizedBox(height: 12),
        for (final c in Capability.values) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(capabilityIcons[c.index], color: accent, size: 20),
            title: Text(c.title),
            subtitle: Text(
              id == null
                  ? c.detail
                  : '${blocked.contains(c.name) ? "对此伙伴关闭" : "跟随系统"} · ${runtime.enabled && runtime.allowed(c) ? "系统已开启" : "系统未开启"}',
              style: caption,
            ),
            value: id == null ? runtime.allowed(c) : !blocked.contains(c.name),
            onChanged: (v) => setState(() {
              if (id == null) {
                runtime.configure(c, on: v, demoScope: v && runtime.scoped(c));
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
          if (c == Capability.screen && id == null && runtime.allowed(c))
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
                trailing: id == null
                    ? TextButton(
                        onPressed: () => setState(
                          () => runtime.setScope(
                            c,
                            item['target'] as String,
                            false,
                          ),
                        ),
                        child: const Text('撤销'),
                      )
                    : null,
              ),
            if (id == null && runtime.enabled && runtime.allowed(c))
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: c == Capability.browser ? _grantSite : _grantApp,
                  icon: const Icon(LucideIcons.plus, size: 16),
                  label: Text(c == Capability.browser ? '授权网站' : '授权运行中的应用'),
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
                trailing: id == null
                    ? TextButton(
                        onPressed: () =>
                            setState(() => runtime.revoke(item['id'] as int)),
                        child: const Text('撤销'),
                      )
                    : null,
              ),
            if (id == null && runtime.allowed(c))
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
                        key == 'files' ? '授权只读目录' : '授权 ${taskScopes[key]}',
                      ),
                    ),
                ],
              ),
          ],
          if (id == null && runtime.allowed(c))
            CheckboxListTile(
              contentPadding: const EdgeInsets.only(left: 38),
              title: const Text('允许内置示例资源', style: caption),
              value: runtime.scoped(c),
              onChanged: (v) => setState(
                () => runtime.configure(c, on: true, demoScope: v == true),
              ),
            ),
          const Divider(height: 1),
        ],
        if (id == null && _feedback != null) Text(_feedback!, style: caption),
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
            onChanged: _running ? null : (v) => setState(() => _action = v!),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _running ? runtime.cancel : () => _run(id),
            icon: Icon(_running ? LucideIcons.square : LucideIcons.play),
            label: Text(_running ? '停止演练' : '开始权限演练'),
          ),
          if (_feedback != null) Text(_feedback!, style: bodyText),
        ],
        const SizedBox(height: 20),
        const Text('近期操作 · 不保存正文和命令输出', style: caption),
        if (runs.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Text('暂无记录'),
          ),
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
      content: SingleChildScrollView(
        child: Text(
          '伙伴 · $who\n操作 · $target\n影响 · $impact\n有效期 · 60 秒，仅本次参数有效。',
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
            options.isEmpty
                ? '请先在系统设置中开启电脑能力并授权具体目录或 Git 模板，确认伙伴已选模型且允许相应能力。'
                : '选择后发送当前输入，仅本轮有效。结果将发送给当前模型，可能产生额外费用。模型需支持原生工具调用。',
            style: caption,
          ),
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
