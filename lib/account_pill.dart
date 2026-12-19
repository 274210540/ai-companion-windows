import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m2_accounts_contract.dart';
import 'forms.dart';
import 'profiles.dart';
import 'theme.dart';

/// Compact Starlight-glass account micro-pill anchored above「系统设置」
/// at the bottom of the left floating island (`v0.9.0`).
class ProfileAccountPill extends StatelessWidget {
  const ProfileAccountPill({
    super.key,
    required this.profile,
    required this.isPortableMode,
    required this.onTap,
    this.compact = false,
  });

  final ProfileSummary profile;
  final bool isPortableMode;
  final VoidCallback onTap;
  final bool compact;

  String get _initial {
    final trimmed = profile.displayName.trim();
    return trimmed.isEmpty ? '我' : trimmed.substring(0, 1);
  }

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final pillFill = pal.isDark ? const Color(0x720A172C) : pal.cardGlass;
    final badge = Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: pal.isDark
              ? const [Color(0xFF42598C), Color(0xFF233252)]
              : [pal.accentBright, pal.accentDeep],
        ),
        border: Border.all(color: pal.whisperRim),
      ),
      child: Text(
        _initial,
        style: const TextStyle(
          color: Color(0xFFF6FAFF),
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    if (compact) {
      return Tooltip(
        message: '本地账户：${profile.displayName}',
        child: Material(
          color: pillFill,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: pal.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(padding: const EdgeInsets.all(6), child: badge),
          ),
        ),
      );
    }

    return Material(
      color: pillFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              badge,
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            profile.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: pal.ink,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (profile.hasPin) ...[
                          const SizedBox(width: 4),
                          Icon(LucideIcons.lock, size: 12, color: pal.accent),
                        ],
                      ],
                    ),
                    Text(
                      isPortableMode ? '便携模式 · 本地隔离' : '本地账户',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: pal.muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronsUpDown, size: 15, color: pal.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the Starlight-glass local account switcher / creator modal.
/// Returns `true` if the active profile changed or locked, `false` otherwise.
Future<bool> showAccountSwitcherDialog(
  BuildContext context, {
  required M2AccountsRepository repository,
  VoidCallback? onOpenBackupSettings,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => _AccountSwitcherDialog(
        repository: repository,
        onOpenBackupSettings: onOpenBackupSettings,
      ),
    ) ??
    false;

class _AccountSwitcherDialog extends StatefulWidget {
  const _AccountSwitcherDialog({
    required this.repository,
    this.onOpenBackupSettings,
  });

  final M2AccountsRepository repository;
  final VoidCallback? onOpenBackupSettings;

  @override
  State<_AccountSwitcherDialog> createState() => _AccountSwitcherDialogState();
}

class _AccountSwitcherDialogState extends State<_AccountSwitcherDialog> {
  final _nameCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  bool _creating = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _switchTo(ProfileSummary target) async {
    if (target.isActive || _busy) return;
    String? pin;
    if (target.hasPin) {
      pin = await askProfilePin(context, '解锁账户「${target.displayName}」');
      if (pin == null) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.switchProfile(target.id, pin: pin);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPin(ProfileSummary profile) async {
    final manager = widget.repository;
    if (_busy || manager is! ProfileManager) return;
    final old = profile.hasPin ? await askProfilePin(context, '验证原 PIN') : null;
    if (!mounted || profile.hasPin && old == null) return;
    final next = await askProfilePin(context, '设置本地 PIN', creating: true);
    if (!mounted || next == null) return;
    final repeat = await askProfilePin(context, '再次输入新 PIN', creating: true);
    if (!mounted || repeat == null) return;
    if (next != repeat) {
      setState(() => _error = '两次输入的 PIN 不一致。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await manager.setActivePin(next, previous: old);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manage(ProfileSummary item, bool remove) async {
    String? pin;
    if (remove) {
      if (item.isActive) return;
      if (item.hasPin) {
        pin = await askProfilePin(context, '请验证「${item.displayName}」的 PIN');
        if (pin == null || !mounted) return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('删除账户「${item.displayName}」？'),
          content: const Text('将永久删除该账户的聊天、头像、记忆、凭据和账户内备份。请先切换到该账户并导出需要保留的内容。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('永久删除'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    var name = item.displayName;
    if (!remove) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('修改账户名称'),
          content: TextFormField(
            initialValue: name,
            onChanged: (v) => name = v,
            maxLength: 40,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (remove) {
        await widget.repository.deleteProfile(item.id, pin: pin);
      } else {
        await widget.repository.renameProfile(item.id, name);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入账户名称');
      return;
    }
    final pin = _pinCtrl.text.trim();
    if (pin.isNotEmpty && pin.length < 4) {
      setState(() => _error = 'PIN 锁至少需要 4 位字符');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (pin.isNotEmpty) {
        final approved = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认设置本地 PIN'),
            content: const Text('PIN 只锁定应用入口，不加密本地文件。忘记后不能找回，请妥善保存。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认创建'),
              ),
            ],
          ),
        );
        if (!mounted || approved != true) return;
      }
      final created = await widget.repository.createProfile(
        displayName: name,
        pin: pin.isEmpty ? null : pin,
      );
      await widget.repository.switchProfile(
        created.id,
        pin: pin.isEmpty ? null : pin,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profiles = widget.repository.listProfiles();
    final active = widget.repository.activeProfile();
    return FormDialog(
      eyebrow: '本地账户隔离',
      title: _creating ? '新建本地账户' : '切换或管理本地账户',
      titleIcon: LucideIcons.users,
      width: 480,
      locked: _busy,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0x28FF6B7B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0x55FF6B7B)),
              ),
              child: Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xFFFFB5BE),
                  fontSize: 12.5,
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (!_creating) ...[
            const Text(
              '每个账户拥有独立数据库、记忆、头像与 API 凭据命名空间；切换时会自动中止当前流式回复与后台任务。',
              style: caption,
            ),
            const SizedBox(height: 12),
            for (final item in profiles)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: item.isActive
                      ? const Color(0x2A58B8FF)
                      : const Color(0x88071326),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: item.isActive ? accent : whisperRim,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: _busy ? null : () => _switchTo(item),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            item.isActive
                                ? LucideIcons.checkCircle2
                                : LucideIcons.user,
                            size: 17,
                            color: item.isActive ? accent : muted,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.displayName,
                                  style: const TextStyle(
                                    color: ink,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  item.isActive
                                      ? '当前使用中'
                                      : item.hasPin
                                      ? '点击切换（需 PIN 解锁）'
                                      : '点击切换',
                                  style: caption,
                                ),
                              ],
                            ),
                          ),
                          if (item.isActive &&
                              widget.repository is ProfileManager)
                            IconButton(
                              tooltip: item.hasPin ? '修改 PIN' : '设置 PIN',
                              onPressed: _busy ? null : () => _setPin(item),
                              icon: const Icon(LucideIcons.keyRound, size: 16),
                            ),
                          PopupMenuButton<bool>(
                            tooltip: '管理账户',
                            enabled: !_busy,
                            onSelected: (v) => _manage(item, v),
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: false,
                                child: Text('重命名'),
                              ),
                              if (!item.isActive)
                                const PopupMenuItem(
                                  value: true,
                                  child: Text('删除账户'),
                                ),
                            ],
                          ),
                          if (item.hasPin)
                            const Icon(
                              LucideIcons.lock,
                              size: 14,
                              color: warmGold,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ] else ...[
            const Text('账户名称', style: caption),
            const SizedBox(height: 6),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(hintText: '例如：工作空间 / 个人日记'),
            ),
            const SizedBox(height: 12),
            const Text('本地 PIN 锁（可选，至少 4 位）', style: caption),
            const SizedBox(height: 6),
            TextField(
              controller: _pinCtrl,
              obscureText: true,
              decoration: const InputDecoration(hintText: '留空则不设置 PIN 锁'),
            ),
          ],
        ],
      ),
      actions: [
        if (!_creating) ...[
          if (active.hasPin)
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      await widget.repository.lockActiveProfile();
                      if (context.mounted) Navigator.pop(context, true);
                    },
              icon: const Icon(LucideIcons.lock, size: 15),
              label: const Text('立即锁定'),
            ),
          if (widget.onOpenBackupSettings != null)
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      Navigator.pop(context, false);
                      widget.onOpenBackupSettings!.call();
                    },
              child: const Text('备份与迁移'),
            ),
          FilledButton.icon(
            style: primaryPill,
            onPressed: _busy
                ? null
                : () => setState(() {
                    _creating = true;
                    _error = null;
                  }),
            icon: const Icon(LucideIcons.userPlus, size: 15),
            label: const Text('新建账户'),
          ),
        ] else ...[
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _creating = false;
                    _error = null;
                  }),
            child: const Text('返回'),
          ),
          FilledButton(
            style: primaryPill,
            onPressed: _busy ? null : _create,
            child: const Text('创建并进入'),
          ),
        ],
      ],
    );
  }
}

Future<String?> askProfilePin(
  BuildContext context,
  String title, {
  bool creating = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _PinDialog(title: title, creating: creating),
);

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.title, required this.creating});
  final bool creating;
  final String title;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FormDialog(
    eyebrow: '身份验证',
    title: widget.title,
    titleIcon: LucideIcons.keyRound,
    width: 380,
    body: TextField(
      controller: _ctrl,
      obscureText: true,
      autofocus: true,
      decoration: InputDecoration(
        hintText: '输入本地 PIN',
        helperMaxLines: 3,
        helperText: widget.creating
            ? '至少 4 位。PIN 仅用于本地锁屏，不加密文件，忘记后无法找回。'
            : null,
      ),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        style: primaryPill,
        onPressed: () => Navigator.pop(context, _ctrl.text),
        child: Text(widget.creating ? '确认' : '解锁'),
      ),
    ],
  );
}
