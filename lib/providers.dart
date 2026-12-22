import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'ambient_fx.dart';
import 'backup_archive.dart';
import 'legacy_importer.dart';
import 'profile_host.dart';
import 'settings_accounts.dart';
import 'appearance_panel.dart';
import 'bloom_motion.dart';
import 'chat.dart';
import 'contact_panel.dart';
import 'forms.dart';
import 'memory.dart';
import 'permissions.dart';
import 'store.dart';
import 'theme.dart';
import 'update_panel.dart';
import 'updater.dart';

const vault = FlutterSecureStorage();
const _custom = '自定义';
const _presets = {
  'DeepSeek': 'https://api.deepseek.com',
  'OpenAI': 'https://api.openai.com/v1',
  '阿里云百炼（中国）': 'https://dashscope.aliyuncs.com/compatible-mode/v1',
  '硅基流动（中国）': 'https://api.siliconflow.cn/v1',
  _custom: '',
};
const _tags = {
  'text': '文本',
  'streaming': '流式',
  'tool_calling': '工具',
  'vision': '视觉',
  'audio': '音频',
};

Future<bool> _forget(Store store, String reference) async {
  try {
    await vault.delete(key: store.dataRoot.secretKey(reference));
    return true;
  } catch (_) {
    return false;
  }
}

class SystemSettings extends StatefulWidget {
  const SystemSettings(
    this.store,
    this.client,
    this.catalog, {
    super.key,
    this.openContact,
    this.changeContact,
    this.appearanceChanged,
    this.updateService,
    this.initialSection = 0,
  });
  final void Function(Record)? openContact;
  final VoidCallback? changeContact;
  final VoidCallback? appearanceChanged;
  final LocalUpdateService? updateService;
  final int initialSection;
  final Store store;
  final ChatClient client;
  final OpenAiCatalog catalog;
  @override
  State<SystemSettings> createState() => _SystemSettingsState();
}

class _SystemSettingsState extends State<SystemSettings> {
  String? _notice;
  late int _section = widget.initialSection;
  late final _legacy = LegacyImporter(ProfileHost.of(context)!);
  late final _backups = BackupArchive(ProfileHost.of(context)!);

  static const _backupType = XTypeGroup(label: '星澜账户备份', extensions: ['zip']);
  Future<String?> _exportPath() async {
    final path = (await getSaveLocation(
      suggestedName:
          'Astralis-${DateTime.now().toIso8601String().substring(0, 10)}.aipartner.zip',
      acceptedTypeGroups: [_backupType],
    ))?.path;
    if (path == null || path.toLowerCase().endsWith('.aipartner.zip')) {
      return path;
    }
    final result = '$path.aipartner.zip';
    if (File(result).existsSync()) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('该备份已存在，请另选文件名。')));
      }
      return null;
    }
    return result;
  }

  bool get _shared => _section == 1;
  String? _category;
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _editShared([Record? row]) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MemoryForm.shared(widget.store, memory: row),
    );
    if (mounted && saved == true) {
      setState(() {
        _query.clear();
        _category = null;
      });
    }
  }

  Future<void> _deleteShared([Record? row]) async {
    final all = row == null;
    if (!await confirmAction(
          context,
          all ? '清空全部共享记忆？' : '删除这条共享记忆？',
          '${all ? "包括未显示的条目。" : ""}后续对话将不再从总库读取${all ? "这些" : "这条"}记忆。伙伴原件保留。$deletionNotice',
          action: all ? '清空' : '删除',
        ) ||
        !mounted) {
      return;
    }
    try {
      if (all) {
        widget.store.clearSharedMemories();
      } else {
        widget.store.deleteSharedMemory(row['id'] as int);
      }
      setState(() {});
    } catch (_) {
      _showError();
    }
  }

  void _showError() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('无法更新共享记忆'),
        content: const Text('请检查本地磁盘后重试。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _sharedList() {
    final rows = widget.store.sharedMemories(
      search: _query.text,
      category: _category,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _query,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(LucideIcons.search),
            hintText: '搜索标签或正文',
            suffixIcon: _query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索',
                    onPressed: () => setState(_query.clear),
                    icon: const Icon(LucideIcons.x),
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final type in <String?>[null, ...sharedMemoryTypes])
              ChoiceChip(
                label: Text(type ?? '全部'),
                selected: type == _category,
                showCheckmark: false,
                onSelected: (_) => setState(() => _category = type),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text(
              _query.text.isEmpty && _category == null
                  ? '总库还是空的。可以手动添加，或在伙伴记忆中确认提升。'
                  : '没有匹配的共享记忆。',
              style: caption,
            ),
          ),
        for (final row in rows) _sharedCard(row),
      ],
    );
  }

  Widget _sharedCard(Record row) {
    final owner = row['source_name'] ?? '已删除的伙伴';
    final source = switch (row['origin']) {
      'promotion' => '由 $owner 提升',
      'chat' => '聊天指令 · $owner',
      _ => '手动添加',
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: glassCard(),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    row['type'],
                    if (row['label'] != '') row['label'],
                    if (row['pinned'] == 1) '已置顶',
                  ].join('  ·  '),
                  style: const TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(row['body'] as String, style: bodyText),
                const SizedBox(height: 6),
                Text(
                  '$source   ·   ${displayTime(row['created'] as int)} 创建',
                  style: caption,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '编辑共享记忆',
            onPressed: () => _editShared(row),
            icon: const Icon(LucideIcons.pencil, size: 19),
          ),
          IconButton(
            tooltip: '删除共享记忆',
            onPressed: () => _deleteShared(row),
            icon: const Icon(LucideIcons.trash2, size: 19, color: muted),
          ),
        ],
      ),
    );
  }

  Future<void> _edit([Record? provider]) async {
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _ProviderForm(widget.store, widget.client, widget.catalog, provider),
    );
    if (mounted && result != null) setState(() => _notice = result);
  }

  Future<void> _remove(Record p) async {
    if (!await confirmAction(
          context,
          '删除「${p['name']}」？',
          '这会移除供应商、模型目录和对应密钥。${p['partners']} 位伙伴需要重新选择模型。聊天和记忆会保留。',
        ) ||
        !mounted) {
      return;
    }
    try {
      final accounts = ProfileHost.of(context);
      Future<bool> doDelete() async {
        if (widget.store.isReadOnlyBarrierActive) {
          throw StateError('正在准备安装更新，请稍候…');
        }
        widget.store.deleteProvider(p['id'] as int);
        return _forget(widget.store, p['secret_ref'] as String);
      }

      final removed = accounts != null
          ? await accounts.runNativeMutation(doDelete)
          : await doDelete();
      if (mounted) {
        setState(() => _notice = removed ? '已删除供应商。' : '供应商已删除，系统凭据清理失败。');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _notice = e is StateError ? e.message : '删除失败，请重试。');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _shared ? const <Record>[] : widget.store.providers();
    final enabled = _shared && widget.store.sharedInjection;
    final sharedCount = _shared ? widget.store.sharedMemories().length : 0;
    final activeModels = list.fold<int>(
      0,
      (sum, p) => sum + (p['enabled'] == 1 ? (p['active'] as int) : 0),
    );
    final pal = CompanionPalette.of(context);
    final accounts = ProfileHost.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    return FormDialog(
      eyebrow: '偏好与系统管理',
      title: '系统设置',
      titleIcon: LucideIcons.slidersHorizontal,
      width: 940,
      scrollBody: false,
      body: LayoutBuilder(
        builder: (_, constraints) {
          final wide = constraints.maxWidth >= 680;
          Widget section(
            int index,
            String number,
            String label,
            IconData icon,
          ) {
            final selected = _section == index;
            void select() => setState(() => _section = index);
            return wide
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: navHighlight(
                      selected,
                      Material(
                        color: selected ? pal.selectedFill : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: selected
                                ? pal.hairlineStrong
                                : Colors.transparent,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 11,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          selected: selected,
                          selectedTileColor: Colors.transparent,
                          leading: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                number,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: selected ? pal.accent : pal.subtle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                icon,
                                size: 17,
                                color: selected ? pal.accent : pal.muted,
                              ),
                            ],
                          ),
                          title: Text(
                            label,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected ? pal.ink : pal.muted,
                            ),
                          ),
                          onTap: select,
                        ),
                      ),
                    ),
                  )
                : ChoiceChip(
                    label: Text(label),
                    selected: selected,
                    onSelected: (_) => select(),
                    showCheckmark: false,
                  );
          }

          final tabs = [
            section(2, '01', 'AI 能力与权限', LucideIcons.shieldCheck),
            section(0, '02', '模型供应商', LucideIcons.server),
            section(1, '03', '共享总记忆', LucideIcons.sparkles),
            section(3, '04', '主动消息与更新', LucideIcons.bell),
            if (themeCtrl != null)
              section(4, '05', '主题与色调', LucideIcons.palette),
            if (accounts != null)
              section(5, '06', '账户与备份', LucideIcons.hardDrive),
          ];
          final page = AnimatedSwitcher(
            duration: motionDuration(
              context,
              const Duration(milliseconds: 180),
            ),
            switchInCurve: motionCurve,
            child: SingleChildScrollView(
              key: ValueKey(_section),
              primary: false,
              child: _section == 5 && accounts != null
                  ? AccountsBackupPanel(
                      accounts: accounts,
                      legacyImporter: _legacy,
                      backupService: _backups,
                      pickExportPath: _exportPath,
                      pickImportPath: () async =>
                          (await openFile(acceptedTypeGroups: [_backupType]))
                              ?.path,
                      onOpenReleasesUrl: (_) async {
                        try {
                          await Process.start('explorer.exe', [
                            accounts.manualReleasesUrl,
                          ]);
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('未能打开发布页。')),
                            );
                          }
                        }
                      },
                    )
                  : _section == 4 && themeCtrl != null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(panelRadius),
                            border: Border.all(color: pal.hairlineStrong),
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                pal.ambientOrbA.withValues(
                                  alpha: pal.isDark ? 0.35 : 0.48,
                                ),
                                pal.ambientOrbB.withValues(
                                  alpha: pal.isDark ? 0.25 : 0.35,
                                ),
                                pal.cardGlass,
                              ],
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              editorialEyebrow(
                                'BLOOM 系统色调',
                                color: pal.accent,
                                dot: true,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '选择你喜爱的光影与界面色调',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: pal.ink,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '覆盖晨光素白、暖雾拿铁、樱雾琉璃、星夜流光与暗曜极简五套完整深浅体系，切换即时生效并持久化。',
                                style: captionStyle(context),
                              ),
                              const SizedBox(height: 16),
                              BloomPaletteGrid(controller: themeCtrl),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  Icon(
                                    LucideIcons.sparkles,
                                    size: 16,
                                    color: pal.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '叠加动态星空画布（关闭时使用 Bloom 丝绒光晕画布）',
                                      style: TextStyle(
                                        color: pal.ink,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  Switch(
                                    value: themeCtrl.showStarfield,
                                    onChanged: (v) =>
                                        themeCtrl.setShowStarfield(v),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Icon(
                                    LucideIcons.smile,
                                    size: 16,
                                    color: pal.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '聊天页常驻 60fps 丝滑悬浮小人（支持拖拽与贴贴互动）',
                                      style: TextStyle(
                                        color: pal.ink,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  Switch(
                                    value: themeCtrl.showDeskPet,
                                    onChanged: (v) =>
                                        themeCtrl.setShowDeskPet(v),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: OutlinedButton.icon(
                                  onPressed: () =>
                                      showWallpaperFxDialog(context, themeCtrl),
                                  icon: const Icon(LucideIcons.image, size: 15),
                                  label: const Text('自定义壁纸画布与 6 种氛围特效'),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        AppearancePanel(
                          repository: widget.store,
                          onChanged: (_) => widget.appearanceChanged?.call(),
                        ),
                      ],
                    )
                  : _section == 3
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ContactPanel(
                          widget.store,
                          open: widget.openContact,
                          change: widget.changeContact,
                        ),
                        const SizedBox(height: 16),
                        UpdateCenterPanel(
                          service: widget.updateService ??
                              LocalUpdateService(
                                store: widget.store,
                                dataRoot: widget.store.dataRoot,
                                lockRoot: ProfileHost.of(context)?.home,
                                ownerId: ProfileHost.of(context)?.instanceId,
                                allProfileRootsProvider: () {
                                  final mgr = ProfileHost.of(context);
                                  if (mgr == null) return [widget.store.dataRoot];
                                  return [
                                    for (final pr in mgr.listProfiles())
                                      mgr.dataRootFor(pr.id),
                                  ];
                                },
                                manifestUrl: kDefaultUpdateManifestUrl.isEmpty
                                    ? null
                                    : Uri.tryParse(kDefaultUpdateManifestUrl),
                                betaChannelEnabled: false,
                                onExitRequested: () => exit(0),
                              ),
                        ),
                      ],
                    )
                  : _section == 2
                  ? AccessPanel(widget.store)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(panelRadius),
                            image: pal.isDark
                                ? const DecorationImage(
                                    image: starfall,
                                    fit: BoxFit.cover,
                                    alignment: Alignment(.2, -.25),
                                    opacity: .48,
                                  )
                                : null,
                            gradient: pal.isDark
                                ? null
                                : LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      pal.ambientOrbA.withValues(alpha: 0.42),
                                      pal.ambientOrbB.withValues(alpha: 0.30),
                                      pal.cardGlass,
                                    ],
                                  ),
                            color: pal.isDark ? pal.canvas : null,
                            border: Border.all(color: pal.hairlineStrong),
                          ),
                          child: _shared
                              ? Material(
                                  type: MaterialType.transparency,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      editorialEyebrow(
                                        '共享总库 · 共 $sharedCount 条',
                                        dot: true,
                                      ),
                                      const SizedBox(height: 6),
                                      SwitchListTile(
                                        contentPadding: EdgeInsets.zero,
                                        title: const Text(
                                          '向伙伴提供共享记忆',
                                          style: TextStyle(
                                            fontSize: 19,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        subtitle: Padding(
                                          padding: const EdgeInsets.only(
                                            top: 6,
                                          ),
                                          child: Text(
                                            '${enabled ? "仅未隔离的伙伴可读取总库。" : "已暂停读取，数据保留。"}伙伴间原有互通由各自的隔离开关控制。',
                                            style: const TextStyle(color: ink),
                                          ),
                                        ),
                                        value: enabled,
                                        onChanged: (value) {
                                          try {
                                            widget.store.setSharedInjection(
                                              value,
                                            );
                                            setState(() {});
                                          } catch (_) {
                                            _showError();
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    editorialEyebrow(
                                      list.isEmpty
                                          ? '模型服务 · 尚未接入'
                                          : '模型服务 · ${list.length} 个供应商 · $activeModels 个可用模型',
                                      dot: true,
                                    ),
                                    const SizedBox(height: 8),
                                    const Text(
                                      '接入模型服务',
                                      style: TextStyle(
                                        fontSize: 21,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    const Text(
                                      '在这里统一接入与管理模型，再为每位伙伴自由指定模型。',
                                      style: TextStyle(color: ink),
                                    ),
                                    const SizedBox(height: 14),
                                    const Row(
                                      children: [
                                        Icon(
                                          LucideIcons.lock,
                                          color: accent,
                                          size: 15,
                                        ),
                                        SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            'API Key 保存在 Windows 安全存储中',
                                            style: TextStyle(
                                              color: accent,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                        ),
                        if (_shared) ...[
                          const SizedBox(height: 16),
                          _sharedList(),
                        ] else ...[
                          if (_notice != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                _notice!,
                                style: const TextStyle(color: accent),
                              ),
                            ),
                          const SizedBox(height: 18),
                          if (list.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Text(
                                '尚未添加供应商。可选择预设厂商，或接入兼容 OpenAI 的服务。',
                                style: TextStyle(color: muted),
                              ),
                            ),
                          for (final p in list)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Material(
                                color: cardGlass,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  side: const BorderSide(color: hairline),
                                ),
                                child: ListTile(
                                  onTap: () => _edit(p),
                                  leading: Icon(
                                    LucideIcons.server,
                                    color: p['enabled'] == 1 ? accent : muted,
                                  ),
                                  title: Text(
                                    p['name'] as String,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    "${p['enabled'] == 1 ? '已启用' : '已停用'}  ·  ${p['active']} / ${p['total']} 个模型  ·  ${p['partners']} 位伙伴",
                                    style: caption,
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: '管理供应商',
                                        onPressed: () => _edit(p),
                                        icon: const Icon(
                                          LucideIcons.slidersHorizontal,
                                          size: 19,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '删除供应商',
                                        onPressed: () => _remove(p),
                                        icon: const Icon(
                                          LucideIcons.trash2,
                                          size: 19,
                                          color: muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
            ),
          );
          return wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 204,
                      child: SingleChildScrollView(
                        child: Column(children: tabs),
                      ),
                    ),
                    const VerticalDivider(width: 32),
                    Expanded(child: page),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(spacing: 6, children: tabs),
                    const SizedBox(height: 12),
                    Expanded(child: page),
                  ],
                );
        },
      ),
      actions: [
        if (_section >= 2)
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          )
        else if (_shared) ...[
          TextButton(
            onPressed: () => _deleteShared(),
            child: const Text('清空总库'),
          ),
          FilledButton.icon(
            onPressed: () => _editShared(),
            icon: const Icon(LucideIcons.plus),
            label: const Text('新增共享记忆'),
          ),
        ] else
          FilledButton.icon(
            onPressed: () => _edit(),
            icon: const Icon(LucideIcons.plus),
            label: const Text('添加供应商'),
          ),
      ],
    );
  }
}

class _ProviderForm extends StatefulWidget {
  const _ProviderForm(this.store, this.client, this.catalog, this.provider);
  final Store store;
  final ChatClient client;
  final OpenAiCatalog catalog;
  final Record? provider;
  @override
  State<_ProviderForm> createState() => _ProviderFormState();
}

class _ProviderFormState extends State<_ProviderForm> {
  Record? get _old => widget.provider;
  late String _kind = _presets.containsKey(_old?['kind'])
      ? _old!['kind'] as String
      : _presets.keys.firstWhere(
          (k) => _presets[k] == _old?['base'],
          orElse: () => _old == null ? 'DeepSeek' : _custom,
        );
  late final _name = TextEditingController(
    text: _old?['name'] as String? ?? _kind,
  );
  late final _base = TextEditingController(
    text: _old?['base'] as String? ?? _presets[_kind],
  );
  final _key = TextEditingController(), _manual = TextEditingController();
  late bool _enabled = _old == null || _old!['enabled'] == 1;
  late int? _checked = _old?['checked_at'] as int?;
  late final _models = <String, CatalogModel>{
    if (_old != null)
      for (final row in widget.store.catalog(_old!['id'] as int))
        row['model'] as String: CatalogModel.fromRow(row),
  };
  String _query = '', _busy = '', _message = '';
  bool _ok = false;
  bool get _locked => _busy.isNotEmpty;

  @override
  void dispose() {
    for (final c in [_name, _base, _key, _manual]) {
      c.dispose();
    }
    super.dispose();
  }

  void _status(String message, {bool ok = false}) {
    if (mounted) {
      setState(() {
        _message = message;
        _ok = ok;
      });
    }
  }

  void _resetTarget() {
    _checked = null;
    _message = '';
    for (final m in _models.values) {
      m.enabled = false;
      m.capabilities = {};
    }
  }

  void _add() {
    final id = _manual.text.trim();
    if (_key.text.isNotEmpty &&
        id.contains(_key.text.trim()) &&
        _key.text.trim().length >= 8) {
      _status('密钥只能填在 API Key 栏。');
      return;
    }
    if (id.isEmpty || id.length > 160 || id.contains(RegExp(r'\s'))) {
      _status('请填写不含空格的模型 ID。');
      return;
    }
    setState(() {
      _models.putIfAbsent(id, () => CatalogModel(id)).enabled = true;
      _manual.clear();
      _query = '';
      _message = '已启用 $id，请保存更改。';
      _ok = true;
    });
  }

  Future<void> _run(String action) async {
    if (_locked) return;
    final base = _base.text.trim(),
        typed = _key.text.trim(),
        name = _name.text.trim();
    final oldRef = _old?['secret_ref'] as String?;
    String? pending;
    setState(() {
      _busy = action;
      _message = '';
    });
    try {
      final url = completionUrl(base, allowLoopback: kDebugMode);
      final changed =
          _old != null &&
          completionUrl(_old!['base'] as String, allowLoopback: true) != url;
      if (name.isEmpty || name.length > 60) {
        throw const ChatProblem('name', '请填写 1 至 60 字的供应商名称。');
      }
      if (!validSecret(typed)) throw const ChatProblem('key', '请检查密钥字符和长度。');
      if (changed && typed.isEmpty) {
        throw const ChatProblem('key', '服务地址已更换，请重新填写该服务的 API Key。');
      }
      final secret = typed.isNotEmpty || oldRef == null
          ? typed
          : await vault.read(key: widget.store.dataRoot.secretKey(oldRef)) ??
                '';
      if (secret.isEmpty && url.scheme == 'https') {
        throw const ChatProblem('key', '请填写 API Key。');
      }
      if (secret.length >= 8 &&
          [base, name, ..._models.keys].any((s) => s.contains(secret))) {
        throw const ChatProblem('key', '密钥只能填在 API Key 栏。');
      }
      if (!mounted) return;
      final selected = _models.values.where((m) => m.enabled).firstOrNull;
      if (action == '测试连接' && selected != null) {
        await widget.client
            .stream(
              base: base,
              model: selected.id,
              secret: secret,
              messages: const [
                {'role': 'user', 'content': '请回复“连接成功”。'},
              ],
            )
            .drain<void>();
        if (!mounted) return;
        _checked = DateTime.now().millisecondsSinceEpoch;
        selected.capabilities = {
          ...selected.capabilities,
          'text': true,
          'streaming': true,
        };
        _status('连接成功，${selected.id} 已返回流式文本。', ok: true);
      } else if (action != '保存供应商') {
        final entries = await widget.catalog.fetch(base, secret);
        if (!mounted) return;
        _checked = DateTime.now().millisecondsSinceEpoch;
        if (action == '测试连接') {
          _status('目录接口连接成功。启用模型后可测试流式聊天。', ok: true);
          return;
        }
        final ids = entries.map((m) => m.id).toSet();
        var missing = 0;
        for (final old in _models.values) {
          if (old.source == 'remote' && !ids.contains(old.id) && old.enabled) {
            old.enabled = false;
            missing++;
          }
        }
        for (final m in entries) {
          final previous = _models[m.id];
          if (previous != null) {
            m.enabled = previous.enabled;
            m.capabilities = {...previous.capabilities, ...m.capabilities};
          }
          _models[m.id] = m;
        }
        _status(
          (entries.isEmpty
                  ? '目录返回 0 个模型，可手动添加 ID。'
                  : '已获取 ${entries.length} 个模型，勾选后保存。') +
              (missing > 0 ? ' 本次目录缺少 $missing 个已启用模型，已取消勾选。' : ''),
          ok: true,
        );
      } else {
        if (_manual.text.trim().isNotEmpty) {
          throw const ChatProblem('model', '请先点击「添加模型」，或清空待添加的 ID。');
        }
        if (_models.isEmpty) {
          throw const ChatProblem('model', '请获取模型列表或手动添加模型 ID。');
        }
        if (changed &&
            !await confirmAction(
              context,
              '更换服务地址？',
              '已绑定伙伴后续会向新地址发送对话。请核对目标主机 ${url.host}。',
              action: '更换地址',
            )) {
          return;
        }
        if (!mounted) return;
        final accounts = ProfileHost.of(context);
        Future<bool> doSave() async {
          if (widget.store.isReadOnlyBarrierActive) {
            throw StateError('正在准备安装更新，请稍候…');
          }
          final ref = oldRef != null && typed.isEmpty ? oldRef : newReference();
          if (ref != oldRef && secret.isNotEmpty) {
            pending = ref;
            await vault.write(
              key: widget.store.dataRoot.secretKey(ref),
              value: secret,
            );
          }
          if (widget.store.isReadOnlyBarrierActive) {
            throw StateError('正在准备安装更新，请稍候…');
          }
          widget.store.saveProvider(
            id: _old?['id'] as int?,
            name: name,
            kind: _kind,
            base: base,
            reference: ref,
            enabled: _enabled,
            models: _models.values,
            checkedAt: _checked,
          );
          pending = null;
          return oldRef == null ||
              oldRef == ref ||
              await _forget(widget.store, oldRef);
        }

        final cleaned = accounts != null
            ? await accounts.runNativeMutation(doSave)
            : await doSave();
        if (mounted) {
          Navigator.pop(context, cleaned ? '已保存 $name。' : '已保存，旧密钥清理失败。');
        }
      }
    } on ChatProblem catch (e) {
      _status(e.message);
    } catch (_) {
      final pendingRef = pending;
      if (pendingRef != null) await _forget(widget.store, pendingRef);
      _status('操作失败，请检查 Windows 安全存储和本地数据目录。');
    } finally {
      if (mounted) setState(() => _busy = '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _models.values
        .where((m) => m.id.toLowerCase().contains(_query))
        .toList();
    final count = _models.values.where((m) => m.enabled).length;
    final fetch = _models.values.any((m) => m.fetchedAt != null)
        ? '刷新模型列表'
        : '获取模型列表';
    Widget action(String label, IconData icon) => OutlinedButton.icon(
      onPressed: _locked ? null : () => _run(label),
      icon: Icon(icon, size: 17),
      label: Text(label),
    );
    return FormDialog(
      locked: _locked,
      width: 720,
      title: _old == null ? '添加供应商' : '管理供应商',
      titleIcon: LucideIcons.server,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _kind,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '厂商'),
                  items: [
                    for (final k in _presets.keys)
                      DropdownMenuItem(
                        value: k,
                        child: Text(k, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _locked
                      ? null
                      : (v) => setState(() {
                          if (v == null || v == _kind) return;
                          _name.text = v == _custom ? '' : v;
                          _kind = v;
                          _base.text = _presets[v]!;
                          _key.clear();
                          _resetTarget();
                        }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _name,
                  enabled: !_locked,
                  decoration: const InputDecoration(labelText: '显示名称'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _base,
            enabled: !_locked,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => setState(() {
              _key.clear();
              _resetTarget();
            }),
            decoration: const InputDecoration(
              labelText: 'API Base URL',
              hintText: 'https://api.example.com/v1',
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('api-key'),
            controller: _key,
            enabled: !_locked,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => setState(() {
              _checked = null;
              _message = '';
            }),
            decoration: InputDecoration(
              labelText: 'API Key',
              prefixIcon: const Icon(LucideIcons.lock, size: 18),
              hintText: _old == null ? '保存至 Windows 安全存储' : '地址未变时留空保留当前密钥',
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              action('测试连接', LucideIcons.zap),
              action(fetch, LucideIcons.refreshCw),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: _enabled,
                    onChanged: _locked
                        ? null
                        : (v) => setState(() => _enabled = v),
                  ),
                  Text(_enabled ? '启用供应商' : '已停用', style: caption),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            count == 0
                ? '未选模型时只测试目录接口。获取失败时可手动添加模型。'
                : '测试会向首个启用模型发送一条测试消息，可能产生费用。',
            style: caption,
          ),
          if (_locked)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(),
            ),
          if (_message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _message,
                style: TextStyle(
                  color: _ok ? accent : Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          const Divider(height: 30),
          Row(
            children: [
              const Text(
                '模型目录',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Text(
                '已启用 $count / ${_models.length}',
                style: const TextStyle(color: accent, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _manual,
                  enabled: !_locked,
                  onSubmitted: (_) => _add(),
                  decoration: const InputDecoration(
                    labelText: '手动添加模型 ID',
                    hintText: '输入供应商提供的完整模型 ID',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: _locked ? null : _add,
                child: const Text('添加模型'),
              ),
            ],
          ),
          if (_models.length > 6) ...[
            const SizedBox(height: 10),
            TextField(
              key: ValueKey(_models.length),
              enabled: !_locked,
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              decoration: const InputDecoration(
                prefixIcon: Icon(LucideIcons.search),
                hintText: '筛选模型',
              ),
            ),
          ],
          if (_models.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (entries.isEmpty)
              const Text('没有匹配的模型', style: caption)
            else
              SizedBox(
                height: (entries.length * 76.0).clamp(76.0, 250.0),
                child: ListView.builder(
                  primary: false,
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final m = entries[i];
                    return CheckboxListTile(
                      value: m.enabled,
                      onChanged: _locked
                          ? null
                          : (value) => setState(() => m.enabled = value!),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                      title: Text(
                        m.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          switch (m.source) {
                            'manual' => '手动',
                            'legacy' => '旧配置',
                            _ => '目录',
                          },
                          for (final tag in _tags.entries)
                            if (m.capabilities[tag.key] == true)
                              tag.value
                            else if (m.capabilities[tag.key] == false)
                              '不支持${tag.value}',
                          if (m.capabilities.length < _tags.length)
                            m.capabilities.isEmpty ? '能力未验证' : '其余未验证',
                        ].join('  ·  '),
                        style: caption,
                      ),
                      secondary: Tooltip(
                        message: [
                          for (final tag in _tags.entries)
                            "${tag.value}  ${switch (m.capabilities[tag.key]) {
                              true => '支持',
                              false => '不支持',
                              null => '未验证',
                            }}",
                        ].join('\n'),
                        child: const Icon(
                          LucideIcons.info,
                          size: 17,
                          color: muted,
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _locked ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _locked ? null : () => _run('保存供应商'),
          child: const Text('保存供应商'),
        ),
      ],
    );
  }
}

class ModelPicker extends StatefulWidget {
  const ModelPicker(this.store, this.modelId, {super.key});
  final Store store;
  final int? modelId;
  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  late final _providers = widget.store
      .providers()
      .where((p) => p['enabled'] == 1 && p['active'] != 0)
      .toList();
  late int? _provider = widget.modelId == null
      ? null
      : widget.store.model(widget.modelId!)?['provider_id'] as int?;
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final models = _provider == null
        ? <Record>[]
        : widget.store
              .catalog(_provider!)
              .where(
                (m) =>
                    m['enabled'] == 1 &&
                    (m['model'] as String).toLowerCase().contains(_query),
              )
              .toList();
    return FormDialog(
      title: '选择聊天模型',
      titleIcon: LucideIcons.orbit,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_providers.isEmpty)
            const Text('还没有可用模型。请前往系统设置，添加供应商并启用模型。')
          else ...[
            DropdownButtonFormField<int>(
              initialValue: _provider,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '供应商'),
              items: [
                for (final p in _providers)
                  DropdownMenuItem(
                    value: p['id'] as int,
                    child: Text(
                      p['name'] as String,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (id) => setState(() {
                _provider = id;
                _query = '';
              }),
            ),
            const SizedBox(height: 14),
            if (_provider != null) ...[
              TextField(
                key: ValueKey(_provider),
                onChanged: (v) =>
                    setState(() => _query = v.trim().toLowerCase()),
                decoration: const InputDecoration(
                  hintText: '搜索已启用的模型',
                  prefixIcon: Icon(LucideIcons.search),
                ),
              ),
              const SizedBox(height: 8),
              if (models.isEmpty)
                const Text('没有匹配的模型', style: caption)
              else
                SizedBox(
                  height: (models.length * 58.0).clamp(58.0, 290.0),
                  child: ListView.builder(
                    primary: false,
                    itemCount: models.length,
                    itemBuilder: (context, i) {
                      final m = models[i];
                      return ListTile(
                        title: Text(
                          m['model'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: m['id'] == widget.modelId,
                        trailing: Icon(
                          m['id'] == widget.modelId
                              ? LucideIcons.check
                              : LucideIcons.chevronRight,
                        ),
                        onTap: () => Navigator.pop(context, m['id'] as int),
                      );
                    },
                  ),
                ),
            ],
          ],
        ],
      ),
      actions: [
        if (widget.modelId != null)
          TextButton(
            onPressed: () => Navigator.pop(context, -1),
            child: const Text('解除绑定'),
          ),
        if (_providers.isEmpty)
          FilledButton(
            onPressed: () => Navigator.pop(context, -2),
            child: const Text('前往系统设置'),
          )
        else
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
      ],
    );
  }
}
