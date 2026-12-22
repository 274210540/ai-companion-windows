import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m4_updater_contract.dart';
import 'theme.dart';

/// Standalone Starlight-glass panel for `05 主动消息与更新` (`v0.11.0 → v1.0.0`).
///
/// Enforces M4 security & UX contracts:
/// - Displays Ed25519 signature & SHA-256 verification badges; refuses install
///   button unless `manifest.signatureVerified == true`.
/// - Supports「稍后提醒」without force-closing the user's app.
/// - When a [RollbackDbConflict] is present after binary rollback, clearly
///   reports how many newer messages/memories exist and refuses to silently
///   overwrite them.
class UpdateCenterPanel extends StatefulWidget {
  const UpdateCenterPanel({super.key, required this.service});

  final M4UpdateService service;

  @override
  State<UpdateCenterPanel> createState() => _UpdateCenterPanelState();
}

class _UpdateCenterPanelState extends State<UpdateCenterPanel> {
  late UpdateUiState _state;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _state = widget.service.currentState();
  }

  Future<void> _runState(Future<UpdateUiState> Function() op) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final next = await op();
      if (mounted) setState(() => _state = next);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflict = _state.rollbackConflict;
    final manifest = _state.manifest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (conflict != null) ...[
          GlassSurface(
            radius: 18,
            color: const Color(0xA6201319),
            edge: warmGold.withValues(alpha: 0.55),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(LucideIcons.shieldAlert, size: 17, color: warmGold),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '程序回退保护：检测到更高版本数据库（禁止静默覆盖）',
                        style: TextStyle(
                          color: ink,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '当前程序最高支持 Schema v${conflict.currentAppMaxSchema}，磁盘库为 Schema v${conflict.detectedDbSchema}，'
                  '包含比升级前快照多出的 ${conflict.newerMessagesCount} 条对话与 ${conflict.newerMemoriesCount} 条记忆。'
                  '完整新库副本已保留于：${conflict.preservedNewDbCopyPath}',
                  style: caption,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => setState(
                              () => _notice = '已保持新库不动，等待新版修复后即可继续使用全部新对话。',
                            ),
                      child: const Text('保留新库等待新版'),
                    ),
                    FilledButton(
                      style: primaryPill,
                      onPressed: _busy
                          ? null
                          : () async {
                              setState(() => _busy = true);
                                try {
                                  await widget.service
                                      .restoreSnapshotPreservingNewCopy(conflict);
                                  if (mounted) {
                                    setState(
                                      () => _notice =
                                          '已另存新库副本并恢复升级前快照，无任何新对话被静默丢弃。',
                                    );
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    setState(() => _notice = '恢复失败：$e');
                                  }
                                } finally {
                                  if (mounted) setState(() => _busy = false);
                                }
                            },
                      child: const Text('另存新库副本并恢复快照'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        GlassSurface(
          radius: 18,
          color: islandGlass,
          edge: whisperRim,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(LucideIcons.sparkles, size: 16, color: accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '当前版本：v${_state.currentVersion}',
                      style: const TextStyle(
                        color: ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    style: primaryPill,
                    onPressed: _busy
                        ? null
                        : () => _runState(widget.service.checkForUpdates),
                    icon: const Icon(LucideIcons.refreshCw, size: 14),
                    label: Text(
                      _state.phase == UpdatePhase.checking ? '检查中…' : '检查更新',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('稳定版通道'),
                    selected: _state.channel == UpdateChannel.stable,
                    onSelected: _busy
                        ? null
                        : (_) => _runState(
                            () => widget.service.setChannel(
                              UpdateChannel.stable,
                            ),
                          ),
                  ),
                  ChoiceChip(
                    label: const Text('测试版通道（暂未开放）'),
                    selected: _state.channel == UpdateChannel.beta,
                    onSelected: null,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '更新全程经 Ed25519 公钥验签与 SHA-256 校验；安装器仅替换 app/ 程序目录，绝不触碰 userdata/ 用户数据。',
                style: caption,
              ),
              if (_state.errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  _state.errorMessage!,
                  style: const TextStyle(
                    color: Color(0xFFFFA5B0),
                    fontSize: 12.5,
                  ),
                ),
              ],
              if (_notice != null) ...[
                const SizedBox(height: 10),
                Text(
                  _notice!,
                  style: const TextStyle(color: accent, fontSize: 12.5),
                ),
              ],
              if (manifest != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0x8A071326),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: whisperRim),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '发现新版本 v${manifest.version}（Build ${manifest.buildNumber} · ${(manifest.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB）'
                        '${manifest.signatureVerified ? " · Ed25519 验签通过" : " · 签名未通过（已阻止）"}',
                        style: const TextStyle(
                          color: ink,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(manifest.notesMarkdown, style: caption),
                      if (_state.phase == UpdatePhase.downloading) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(value: _state.downloadProgress),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () async {
                                    await widget.service.remindLater();
                                    if (mounted) {
                                      setState(
                                        () => _notice = '已设为稍后提醒，不会中断当前对话。',
                                      );
                                    }
                                  },
                            child: const Text('稍后提醒'),
                          ),
                          if (_state.phase == UpdatePhase.readyToInstall)
                            FilledButton.icon(
                              style: primaryPill,
                              onPressed: !_busy && manifest.signatureVerified
                                  ? () async {
                                      setState(() {
                                        _busy = true;
                                        _notice = null;
                                      });
                                      try {
                                        await widget.service
                                            .launchInstallerAndExit();
                                      } catch (e) {
                                        if (mounted) {
                                          setState(
                                            () => _notice = '启动更新安装器失败：$e',
                                          );
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(() => _busy = false);
                                        }
                                      }
                                    }
                                  : null,
                              icon: const Icon(LucideIcons.rocket, size: 14),
                              label: const Text('立即重启并安全安装'),
                            )
                          else
                            FilledButton.icon(
                              style: primaryPill,
                              onPressed: !_busy && manifest.signatureVerified
                                  ? () => _runState(
                                      widget.service.downloadAndVerify,
                                    )
                                  : null,
                              icon: const Icon(LucideIcons.download, size: 14),
                              label: const Text('下载并校验安装包'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
