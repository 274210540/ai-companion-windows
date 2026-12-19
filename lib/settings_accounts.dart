import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m2_accounts_contract.dart';
import 'theme.dart';

/// Standalone Starlight-glass panel for `02 账户与备份` (`v0.9.0` · Update 1).
///
/// Enforces every M2 security invariant at the UI layer:
/// - Legacy migration never runs silently; requires explicit user confirmation.
/// - Backup export excludes API keys by default; encrypted export requires a
///   confirmed independent passphrase (>= 8 chars). Plaintext keys are never
///   offered.
/// - Backup import runs a Dry Run preview first, surfaces cross-device
///   re-authorization warnings prominently, and defaults to creating a new
///   isolated local profile.
/// - "关于与版本发布" exposes ONLY a user-clicked fixed GitHub Releases link
///   (zero background network polling in M2).
class AccountsBackupPanel extends StatefulWidget {
  const AccountsBackupPanel({
    super.key,
    required this.accounts,
    required this.legacyImporter,
    required this.backupService,
    required this.pickExportPath,
    required this.pickImportPath,
    required this.onOpenReleasesUrl,
    this.onProfileChanged,
  });

  final M2AccountsRepository accounts;
  final M2LegacyImporterContract legacyImporter;
  final M2BackupService backupService;
  final Future<String?> Function() pickExportPath;
  final Future<String?> Function() pickImportPath;
  final ValueChanged<String> onOpenReleasesUrl;
  final VoidCallback? onProfileChanged;

  @override
  State<AccountsBackupPanel> createState() => _AccountsBackupPanelState();
}

class _AccountsBackupPanelState extends State<AccountsBackupPanel> {
  LegacyProbeResult _legacy = LegacyProbeResult.none;
  bool _probing = true;
  bool _migrating = false;
  bool _exporting = false;
  bool _includeEncryptedSecrets = false;
  final _exportPass = TextEditingController();
  final _exportPassConfirm = TextEditingController();

  BackupDryRunPreview? _preview;

  final _importProfileName = TextEditingController(text: '导入的备份账户');
  final _importPass = TextEditingController();
  bool _importing = false;

  String? _statusMessage;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _probeLegacy();
  }

  @override
  void dispose() {
    _exportPass.dispose();
    _exportPassConfirm.dispose();
    _importProfileName.dispose();
    _importPass.dispose();
    super.dispose();
  }

  Future<void> _probeLegacy() async {
    try {
      final result = await widget.legacyImporter.probeLegacyData();
      if (mounted) {
        setState(() {
          _legacy = result;
          _probing = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _probing = false;
          _errorMessage = '无法读取旧库，请先退出旧版并确认文件完整。原数据未修改。';
        });
      }
    }
  }

  bool get _canExport {
    if (_exporting) return false;
    if (!_includeEncryptedSecrets) return true;
    final p1 = _exportPass.text;
    return p1.length >= 8 && p1 == _exportPassConfirm.text;
  }

  Future<void> _runMigration() async {
    if (_migrating || !_legacy.detected) return;
    setState(() {
      _migrating = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final result = await widget.legacyImporter.migrateLegacyData(
        targetProfileName: '旧版迁移账户',
      );
      if (mounted) {
        setState(() {
          _legacy = LegacyProbeResult.none;
          _statusMessage =
              '旧版数据已无损迁入（${result.migratedPartners} 位伙伴，${result.migratedMessages} 条消息），原始旧目录已保留不动。';
        });
        widget.onProfileChanged?.call();
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = '迁移未完成，原数据未受影响：$e');
    } finally {
      if (mounted) setState(() => _migrating = false);
    }
  }

  Future<void> _runExport() async {
    if (!_canExport) return;
    final path = await widget.pickExportPath();
    if (!mounted || path == null || path.trim().isEmpty) return;
    setState(() {
      _exporting = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final outPath = await widget.backupService.exportArchive(
        BackupExportRequest(
          destinationPath: path,
          includeEncryptedSecrets: _includeEncryptedSecrets,
          passphrase: _includeEncryptedSecrets ? _exportPass.text : null,
        ),
      );
      if (mounted) {
        setState(() {
          _statusMessage = _includeEncryptedSecrets
              ? '备份已导出至 $outPath。仅 API 密钥已加密，请妥善保管聊天和记忆。'
              : '已导出安全备份包：$outPath（已排除 API 密钥，零明文凭据）';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _pickAndPreviewImport() async {
    if (_importing) return;
    final path = await widget.pickImportPath();
    if (!mounted || path == null || path.trim().isEmpty) return;
    setState(() {
      _importing = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final preview = await widget.backupService.previewArchive(path);
      if (mounted) {
        setState(() {
          _preview = preview;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = '备份校验失败（已阻止导入）：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _confirmImport() async {
    final preview = _preview;
    if (preview == null || _importing) return;
    if (preview.includesEncryptedSecrets && _importPass.text.isEmpty) {
      setState(() => _errorMessage = '该备份包包含加密密钥，请先输入备份口令');
      return;
    }
    setState(() {
      _importing = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final profile = await widget.backupService.importArchive(
        preview: preview,
        strategy: BackupImportStrategy.asNewProfile,
        targetProfileName: _importProfileName.text.trim().isEmpty
            ? '导入的备份账户'
            : _importProfileName.text.trim(),
        passphrase: preview.includesEncryptedSecrets ? _importPass.text : null,
      );
      if (mounted) {
        setState(() {
          _preview = null;
          _importPass.clear();
          _statusMessage = preview.crossDeviceRequiresReauth
              ? '已导入账户「${profile.displayName}」。检测到跨设备备份，电脑目录与设备权限已安全重置，请在「AI 能力与权限」按需重新授权。'
              : '已导入账户「${profile.displayName}」。';
        });
        widget.onProfileChanged?.call();
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.accounts.activeProfile();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_statusMessage != null) ...[
          _Banner(
            color: accent,
            icon: LucideIcons.checkCircle2,
            text: _statusMessage!,
          ),
          const SizedBox(height: 10),
        ],
        if (_errorMessage != null) ...[
          _Banner(
            color: dangerSolid,
            icon: LucideIcons.alertTriangle,
            text: _errorMessage!,
          ),
          const SizedBox(height: 10),
        ],
        GlassSurface(
          radius: 18,
          color: islandGlass,
          edge: whisperRim,
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Icon(LucideIcons.shieldCheck, size: 18, color: accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前本地账户：${active.displayName}',
                      style: const TextStyle(
                        color: ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${widget.accounts.isPortableMode ? "便携模式" : "标准模式"} · 数据根目录：${widget.accounts.dataRootDisplayPath}',
                      style: caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!_probing && _legacy.detected) ...[
          const SizedBox(height: 12),
          GlassSurface(
            radius: 18,
            color: const Color(0x9E0E1A2D),
            edge: warmGold.withValues(alpha: 0.45),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(LucideIcons.history, size: 17, color: warmGold),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '探测到旧版本本地数据（需你确认后迁移）',
                        style: TextStyle(
                          color: ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '共发现 ${_legacy.partnerCount} 位伙伴、${_legacy.sessionCount} 段会话、${_legacy.messageCount} 条消息、${_legacy.memoryCount} 条记忆、${_legacy.providerCount} 个供应商。迁移前会先完整备份并在临时目录完成完整性校验，原始旧目录保持只读不动。',
                  style: caption,
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  style: primaryPill,
                  onPressed: _migrating ? null : _runMigration,
                  icon: const Icon(LucideIcons.arrowRightLeft, size: 15),
                  label: Text(_migrating ? '正在安全迁移…' : '确认无损迁移为新账户'),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        GlassSurface(
          radius: 18,
          color: islandGlass,
          edge: whisperRim,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(LucideIcons.archive, size: 16, color: accent),
                  SizedBox(width: 8),
                  Text(
                    '导出 .aipartner.zip 备份',
                    style: TextStyle(
                      color: ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                '默认不含 API 密钥。只有勾选的密钥会加密，聊天、记忆与头像仍可读取，请勿公开分享。',
                style: caption,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '附加加密 API 密钥（AES-256-GCM 独立口令）',
                      style: TextStyle(color: ink, fontSize: 13),
                    ),
                  ),
                  Switch(
                    value: _includeEncryptedSecrets,
                    onChanged: (v) =>
                        setState(() => _includeEncryptedSecrets = v),
                  ),
                ],
              ),
              if (_includeEncryptedSecrets) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _exportPass,
                  obscureText: true,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: '设置独立备份口令（至少 8 位）',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _exportPassConfirm,
                  obscureText: true,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(hintText: '再次输入备份口令确认'),
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  style: primaryPill,
                  onPressed: _canExport ? _runExport : null,
                  icon: const Icon(LucideIcons.download, size: 15),
                  label: Text(_exporting ? '正在打包校验…' : '选择位置并导出备份'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        GlassSurface(
          radius: 18,
          color: islandGlass,
          edge: whisperRim,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(LucideIcons.folderInput, size: 16, color: accent),
                  SizedBox(width: 8),
                  Text(
                    '导入 .aipartner.zip 备份（先预演校验，再落盘）',
                    style: TextStyle(
                      color: ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_preview == null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _importing ? null : _pickAndPreviewImport,
                    icon: const Icon(LucideIcons.fileSearch, size: 15),
                    label: Text(_importing ? '正在校验完整性…' : '选择备份包并预演差异'),
                  ),
                )
              else ...[
                Text(
                  '校验通过 · 来源版本 ${_preview!.sourceAppVersion}（Schema v${_preview!.sourceSchemaVersion}）· '
                  '${_preview!.partnerCount} 位伙伴 / ${_preview!.sessionCount} 会话 / ${_preview!.messageCount} 消息 / ${_preview!.memoryCount} 记忆',
                  style: const TextStyle(color: ink, fontSize: 13),
                ),
                if (_preview!.crossDeviceRequiresReauth) ...[
                  const SizedBox(height: 8),
                  const _Banner(
                    color: warmGold,
                    icon: LucideIcons.shieldAlert,
                    text: '检测到跨电脑备份：导入后将自动重置电脑目录与设备权限，需在新电脑重新显式授权。',
                  ),
                ],
                if (_preview!.conflictNotes.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '冲突提示：${_preview!.conflictNotes.join("；")}',
                    style: caption,
                  ),
                ],
                const SizedBox(height: 10),
                const Text('导入为独立账户，保留当前账户的全部内容。', style: caption),
                const SizedBox(height: 8),
                TextField(
                  controller: _importProfileName,
                  decoration: const InputDecoration(hintText: '新账户名称'),
                ),
                if (_preview!.includesEncryptedSecrets) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _importPass,
                    obscureText: true,
                    decoration: const InputDecoration(
                      hintText: '输入导出时设置的备份口令以解密 API 密钥',
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    TextButton(
                      onPressed: _importing
                          ? null
                          : () => setState(() => _preview = null),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: primaryPill,
                      onPressed: _importing ? null : _confirmImport,
                      child: Text(_importing ? '正在导入…' : '确认导入'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        GlassSurface(
          radius: 18,
          color: islandGlass,
          edge: whisperRim,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const Icon(LucideIcons.externalLink, size: 15, color: muted),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '关于与发布页：当前版本不做后台联网轮询，可手动打开发布页获取更新包。',
                  style: caption,
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () =>
                    widget.onOpenReleasesUrl(widget.accounts.manualReleasesUrl),
                child: const Text('打开 GitHub Releases'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.icon, required this.text});

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(color: ink, fontSize: 12.5, height: 1.45),
          ),
        ),
      ],
    ),
  );
}
