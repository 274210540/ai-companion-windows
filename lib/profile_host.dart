import 'package:material_ui/material_ui.dart';

import 'account_pill.dart';
import 'contracts/m4_updater_contract.dart';
import 'data_root.dart';
import 'profiles.dart';
import 'store.dart' show NewerSchemaException, Store;
import 'theme.dart';
import 'update_panel.dart';
import 'updater.dart';

/// Each account owns a fresh navigator, including dialogs and in-flight work.
class ProfileHost extends StatefulWidget {
  const ProfileHost({
    super.key,
    required this.manager,
    required this.builder,
    this.initialConflict,
    this.initialConflictRoot,
    this.initialConflictProfileId,
    this.initialConflictProfileName,
  });
  final ProfileManager manager;
  final Widget Function(Store) builder;
  final RollbackDbConflict? initialConflict;
  final DataRoot? initialConflictRoot;
  final String? initialConflictProfileId;
  final String? initialConflictProfileName;
  static ProfileManager? of(BuildContext context) =>
      context.findAncestorWidgetOfExactType<ProfileHost>()?.manager;
  @override
  State<ProfileHost> createState() => _ProfileHostState();
}

class _ProfileHostState extends State<ProfileHost> {
  String? error;
  RollbackDbConflict? _conflict;
  DataRoot? _conflictRoot;
  String? _conflictProfileId;
  String? _conflictProfileName;

  @override
  void initState() {
    super.initState();
    _conflict = widget.initialConflict;
    _conflictRoot = widget.initialConflictRoot;
    _conflictProfileId = widget.initialConflictProfileId;
    _conflictProfileName = widget.initialConflictProfileName;
    widget.manager.detached = () => WidgetsBinding.instance.endOfFrame;
  }

  @override
  void dispose() {
    widget.manager.detached = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final manager = widget.manager;
    return ListenableBuilder(
      listenable: manager,
      builder: (_, _) {
        final store = manager.store;
        if (store != null) {
          return KeyedSubtree(
            key: ValueKey(manager.epoch),
            child: widget.builder(store),
          );
        }
        final conflict = _conflict;
        final conflictRoot = _conflictRoot;
        if (conflict != null && conflictRoot != null) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: companionTheme(),
            home: Scaffold(
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '账户「${_conflictProfileName ?? '当前账户'}」数据库版本高于当前程序',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text('你可以保留完整新库副本后恢复该账户快照，或返回切换其他兼容账户。'),
                        const SizedBox(height: 16),
                        UpdateCenterPanel(
                          service: LocalUpdateService(
                            store: null,
                            dataRoot: conflictRoot,
                            lockRoot: manager.home,
                            rollbackConflict: conflict,
                            onRestoreSnapshot: _conflictProfileId == null
                                ? null
                                : (c) => manager.restoreInactiveProfileSnapshot(
                                      _conflictProfileId!,
                                      c,
                                    ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            setState(() {
                              _conflict = null;
                              _conflictRoot = null;
                              _conflictProfileId = null;
                              _conflictProfileName = null;
                              error = null;
                            });
                          },
                          icon: const Icon(Icons.switch_account_outlined),
                          label: const Text('返回选择其他兼容账户'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: companionTheme(),
          home: Scaffold(
            body: Center(
              child: manager.transitioning
                  ? const CircularProgressIndicator()
                  : ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 390,
                        maxHeight: 500,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(24),
                        children: [
                          const Icon(Icons.lock_outline, size: 32),
                          const SizedBox(height: 12),
                          const Text(
                            '选择本地账户',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 20),
                          ),
                          if (manager.updateInstallLocked)
                            const Padding(
                              padding: EdgeInsets.only(top: 8),
                              child: Text(
                                '正在准备安装更新，请稍候…',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          if (error != null)
                            Text(error!, textAlign: TextAlign.center),
                          const SizedBox(height: 18),
                          for (final item in manager.listProfiles())
                            Builder(
                              builder: (ctx) => ListTile(
                                enabled: !manager.updateInstallLocked,
                                leading: Icon(
                                  item.hasPin
                                      ? Icons.lock_outline
                                      : Icons.person_outline,
                                ),
                                title: Text(item.displayName),
                                onTap: manager.updateInstallLocked
                                    ? null
                                    : () async {
                                        final pin = item.hasPin
                                            ? await askProfilePin(
                                                ctx,
                                                '解锁账户「${item.displayName}」',
                                              )
                                            : null;
                                        if (!mounted ||
                                            item.hasPin && pin == null) {
                                          return;
                                        }
                                        try {
                                          await manager.switchProfile(
                                            item.id,
                                            pin: pin,
                                          );
                                        } on NewerSchemaException {
                                          final prRoot = manager.dataRootFor(
                                            item.id,
                                          );
                                          RollbackDbConflict? c;
                                          try {
                                            c = detectRollbackDbConflict(
                                              prRoot,
                                              currentAppMaxSchema:
                                                  Store.schemaVersion,
                                            );
                                          } catch (_) {}
                                          if (mounted) {
                                            setState(() {
                                              if (c != null) {
                                                _conflict = c;
                                                _conflictRoot = prRoot;
                                                _conflictProfileId = item.id;
                                                _conflictProfileName =
                                                    item.displayName;
                                              } else {
                                                error =
                                                    '账户「${item.displayName}」数据库版本高于当前程序，且无法生成保护副本。';
                                              }
                                            });
                                          }
                                        } catch (e) {
                                          if (mounted) {
                                            setState(
                                              () => error = e is StateError
                                                  ? e.message
                                                  : '无法打开此账户，请检查数据目录。',
                                            );
                                          }
                                        }
                                      },
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}
