import 'dart:async';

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
            '当前演示范围 · ${scope.isEmpty ? "无" : scope}。模式持续至手动更改。仅在系统授权范围内免去低风险询问，修改及外部操作每次确认。当前版本不会操作真实设备。',
            action: '确认启用',
          ) ||
          !mounted) {
        return;
      }
    }
    setState(() => runtime.setPartner(id, mode, runtime.blocked(id)));
  }

  Future<bool> _ask(Approval request, Future<ToolResult> stop) async {
    if (!mounted) return false;
    final nav = Navigator.of(context, rootNavigator: true);
    final who = widget.store.partner(request.partner)?['name'];
    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('允许这一次操作？'),
        content: Text(
          '伙伴 · $who\n操作 · ${request.action.title}  /  P${request.action.risk}\n目标 · 内置示例\n影响 · 仅模拟演练，不访问电脑数据\n有效期 · 60 秒，仅本次参数有效。',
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
          '当前仅支持权限演练。所有操作限内置示例，不读取文件、屏幕或麦克风。',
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
                  : '${blocked.contains(c.name) ? "对此伙伴关闭" : "跟随系统"} · ${runtime.enabled && runtime.allowed(c) && runtime.scoped(c) ? "示例已授权" : "系统未授权"}',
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
        const Text('近期操作 · 仅记录操作类型及审批结果', style: caption),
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
