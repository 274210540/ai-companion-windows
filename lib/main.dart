import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'ambient_fx.dart';
import 'chat.dart';
import 'auto_tools.dart';
import 'account_pill.dart';
import 'backup_archive.dart';
import 'legacy_importer.dart';
import 'profiles.dart';
import 'profile_host.dart';
import 'bloom_motion.dart';
import 'bridge.dart';
import 'local_files.dart';
import 'chat_search.dart';
import 'contracts/m1_chat_contract.dart';
import 'contracts/m3_workshop_contract.dart';
import 'contracts/m4_updater_contract.dart';
import 'impact_dialog.dart';
import 'forms.dart';
import 'context_panel.dart';
import 'contact_panel.dart';
import 'composer.dart';
import 'data_root.dart';
import 'device_panel.dart';
import 'voice_panel.dart';
import 'queue_dialog.dart';
import 'memory.dart';
import 'permissions.dart';
import 'proactive_scheduler.dart';
import 'providers.dart';
import 'reply_text.dart';
import 'silky_chibi.dart';
import 'sky_motion.dart';
import 'store.dart';
import 'theme.dart';
import 'turn_completion.dart';
import 'update_panel.dart';
import 'updater.dart';
import 'web_bridge.dart';
import 'workshop_view.dart';

RandomAccessFile? _instanceLock;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // P0 #2: Emit compiled build metadata before acquiring instance lock or opening UI.
  for (final a in args) {
    if (a.startsWith('--print-build-info=')) {
      final outPath = a.substring('--print-build-info='.length).trim();
      if (outPath.isEmpty) exit(2);
      try {
        final target = File(outPath);
        target.parent.createSync(recursive: true);
        final tmp = File('$outPath.tmp');
        tmp.writeAsStringSync(jsonEncode(currentBuildMetadata()), encoding: utf8);
        tmp.renameSync(target.path);
        exit(0);
      } catch (_) {
        exit(2);
      }
    }
  }
  try {
    final isWebEngine = args.contains('--web-engine');
    final portable = DataRoot.portableDirectory(
      File(Platform.resolvedExecutable),
    );
    final support = portable == null
        ? await getApplicationSupportDirectory()
        : null;
    final legacyRoot = support == null ? null : DataRoot.installed(support);

    final root = DataRoot(
      portable ?? Directory(p.join(support!.path, 'companion_v2')),
      isPortable: portable != null,
    );
    root.rootDir.createSync(recursive: true);
    final lock = root.instanceLockFile.openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.exclusive);
      _instanceLock = lock;
    } on FileSystemException {
      lock.closeSync();
      if (isWebEngine) exit(2);
      runApp(const CompanionApp(startupError: '已有一个 星澜 · Astralis 窗口在运行。'));
      return;
    }
    final accounts = ProfileManager(
      root,
      legacy: legacyRoot,
      ownsGlobalInstanceLock: true,
    );
    String? healthCheckPath;
    String? updateFailedPath;
    int? shellPid;
    for (final a in args) {
      if (a.startsWith('--post-update-check=')) {
        healthCheckPath = a
            .substring('--post-update-check='.length)
            .trim()
            .replaceAll(RegExp(r'^"|"$'), '');
      } else if (a.startsWith('--update-failed=')) {
        updateFailedPath = a
            .substring('--update-failed='.length)
            .trim()
            .replaceAll(RegExp(r'^"|"$'), '');
      } else if (a.startsWith('--shell-pid=')) {
        shellPid = int.tryParse(a.substring('--shell-pid='.length).trim());
      }
    }
    String? initialUpdateFailedMessage;
    if (updateFailedPath != null &&
        updateFailedPath.isNotEmpty &&
        (healthCheckPath == null || healthCheckPath.isEmpty) &&
        !isWebEngine) {
      initialUpdateFailedMessage = '上一次自动更新未完成，已恢复原版本。';
      try {
        final rf = File(updateFailedPath);
        if (rf.existsSync()) {
          final parsed = jsonDecode(rf.readAsStringSync(encoding: utf8));
          if (parsed is Map &&
              parsed['message'] is String &&
              (parsed['message'] as String).trim().isNotEmpty) {
            initialUpdateFailedMessage = (parsed['message'] as String).trim();
          }
        }
      } catch (_) {}
    }
    final isPostUpdateCheck =
        healthCheckPath != null && healthCheckPath.isNotEmpty;
    RollbackDbConflict? startupConflict;
    DataRoot? startupConflictRoot;
    String? startupConflictProfileId;
    String? startupConflictProfileName;
    try {
      await accounts.initialize();
      // P1 #13: On --post-update-check, probe ALL local profiles via pure read-only
      // PRAGMA user_version (ZERO backup side-effects!) and fail with exit 21 if
      // any profile has a newer schema than this binary supports.
      if (isPostUpdateCheck) {
        for (final prof in accounts.listProfiles()) {
          final prRoot = accounts.dataRootFor(prof.id);
          final ver = readDbSchemaVersionReadOnly(prRoot);
          if (ver != null && ver > Store.schemaVersion) {
            throw NewerSchemaException(ver, Store.schemaVersion);
          }
        }
      }
    } on NewerSchemaException {
      if (isPostUpdateCheck) {
        accounts.dispose();
        _instanceLock?.closeSync();
        _instanceLock = null;
        exit(21);
      }
      // P1 #13: On normal interactive startup, pinpoint the EXACT conflicting
      // profile/root and let ProfileHost offer restore OR switching to another
      // compatible profile instead of bricking all accounts.
      final activeProf = accounts
          .listProfiles()
          .where((prof) => prof.isActive)
          .firstOrNull;
      startupConflictRoot = activeProf != null
          ? accounts.dataRootFor(activeProf.id)
          : root;
      startupConflictProfileId = activeProf?.id;
      startupConflictProfileName = activeProf?.displayName;
      try {
        startupConflict = detectRollbackDbConflict(
          startupConflictRoot,
          currentAppMaxSchema: Store.schemaVersion,
        );
      } catch (_) {}
      final hasOtherCompatible = accounts.listProfiles().any((prof) {
        if (activeProf != null && prof.id == activeProf.id) return false;
        try {
          final v = readDbSchemaVersionReadOnly(accounts.dataRootFor(prof.id));
          return v == null || v <= Store.schemaVersion;
        } catch (_) {
          return false;
        }
      });
      if (!hasOtherCompatible && startupConflict != null) {
        accounts.dispose();
        _instanceLock?.closeSync();
        _instanceLock = null;
        runApp(
          CompanionApp(
            startupError:
                '账户「${startupConflictProfileName ?? '当前账户'}」数据库版本高于当前程序，已阻止旧程序直接打开。',
            rollbackConflict: startupConflict,
            conflictRoot: startupConflictRoot,
            lockRoot: root,
            initialUpdateFailedMessage: initialUpdateFailedMessage,
          ),
        );
        return;
      }
    }
    final configuredManifestUrl = kDefaultUpdateManifestUrl.isEmpty
        ? null
        : Uri.tryParse(kDefaultUpdateManifestUrl);
    if (isWebEngine) {
      int port = 0;
      String token = '';
      for (final a in args) {
        if (a.startsWith('--port=')) {
          port = int.tryParse(a.substring(7)) ?? 0;
        } else if (a.startsWith('--token=')) {
          token = a.substring(8);
        }
      }
      if (port <= 0 || port > 65535 || token.length < 16) exit(2);
      final activeStore = accounts.store;
      final themeCtrl = ThemeController(
        storageDirectory: activeStore?.directory,
      );
      late final AstralisWebBridge bridge;
      bridge = AstralisWebBridge(
        accounts: accounts,
        legacyImporter: LegacyImporter(accounts),
        backupArchive: BackupArchive(accounts),
        updateService: LocalUpdateService(
          storeProvider: () => accounts.store,
          lockRoot: root,
          manifestUrl: configuredManifestUrl,
          betaChannelEnabled: false,
          allProfileRootsProvider: () => [
            for (final pr in accounts.listProfiles())
              accounts.dataRootFor(pr.id),
          ],
          onBeforeInstall: () => bridge.prepareForUpdateInstall(),
          onInstallFailed: () => bridge.recoverFromFailedUpdateInstall(),
          assertInstallBarrierHeld: () => bridge.assertInstallBarrierHeld(),
          shellPid: shellPid,
          launchExe: 'Astralis.exe',
          ownerId: accounts.instanceId,
          onExitRequested: () {
            unawaited(
              Future<void>.delayed(const Duration(milliseconds: 150), () async {
                try {
                  await bridge.close();
                } catch (_) {}
                try {
                  accounts.dispose();
                } catch (_) {}
                try {
                  _instanceLock?.closeSync();
                } catch (_) {}
                _instanceLock = null;
                exit(42);
              }),
            );
          },
        ),
        themeController: themeCtrl,
        token: token,
        client: const OpenAiClient(allowLoopback: kDebugMode),
        catalog: const OpenAiCatalog(allowLoopback: kDebugMode),
      );
      await bridge.start(port: port);
      if (healthCheckPath != null && healthCheckPath.isNotEmpty) {
        final target = File(healthCheckPath);
        final tmp = File('$healthCheckPath.tmp');
        target.parent.createSync(recursive: true);
        tmp.writeAsStringSync(
          jsonEncode({
            'ok': true,
            'version': kCurrentAppVersion,
            'build': kCurrentBuildNumber,
            'schemaVersion': Store.schemaVersion,
            'allProfilesCompatible': true,
            'pageReady': true,
            'mode': 'web-engine',
            'pid': pid,
          }),
        );
        tmp.renameSync(target.path);
      }
      runApp(const SizedBox.shrink());
      return;
    }
    // P1 #7: Shared app-level update coordinator & full-Navigator barrier for native Flutter entry.
    Future<void> Function()? nativeBeforeInstall;
    Future<void> Function()? nativeInstallFailed;
    final nativeInstallBarrier = ValueNotifier<bool>(false);
    final sharedUpdateService = LocalUpdateService(
      storeProvider: () => accounts.store,
      lockRoot: root,
      manifestUrl: configuredManifestUrl,
      betaChannelEnabled: false,
      allProfileRootsProvider: () => [
        for (final pr in accounts.listProfiles()) accounts.dataRootFor(pr.id),
      ],
      onBeforeInstall: () async {
        // P1 #7: Freeze entire Navigator UI, lock profile & native writes, drain
        // all in-flight async operations (abort on timeout), stop scheduler/tools/live,
        // and enforce SQLite PRAGMA query_only read-only barrier.
        nativeInstallBarrier.value = true;
        accounts.updateInstallLocked = true;
        await accounts.waitForIdle(const Duration(seconds: 5));
        if (nativeBeforeInstall != null) await nativeBeforeInstall!();
        accounts.store?.setReadOnlyBarrier(true);
      },
      onInstallFailed: () async {
        accounts.store?.setReadOnlyBarrier(false);
        accounts.updateInstallLocked = false;
        nativeInstallBarrier.value = false;
        if (nativeInstallFailed != null) await nativeInstallFailed!();
      },
      assertInstallBarrierHeld: () {
        final s = accounts.store;
        if (!accounts.updateInstallLocked ||
            accounts.hasInFlightOp ||
            (s != null && !s.isReadOnlyBarrierActive)) {
          throw StateError('原生更新安装屏障未就绪或仍有在途写入，已中止备份与安装。');
        }
      },
      launchExe: 'companion.exe',
      ownerId: accounts.instanceId,
      onExitRequested: () {
        accounts.dispose();
        _instanceLock?.closeSync();
        _instanceLock = null;
        exit(0);
      },
    );
    runApp(
      ProfileHost(
        manager: accounts,
        initialConflict: startupConflict,
        initialConflictRoot: startupConflictRoot,
        initialConflictProfileId: startupConflictProfileId,
        initialConflictProfileName: startupConflictProfileName,
        builder: (store) => SkyMotion(
          child: CompanionApp(
            store: store,
            updateService: sharedUpdateService,
            installBarrier: nativeInstallBarrier,
            initialUpdateFailedMessage: initialUpdateFailedMessage,
            registerInstallHooks: (before, failed) {
              nativeBeforeInstall = before;
              nativeInstallFailed = failed;
            },
          ),
        ),
      ),
    );
    if (healthCheckPath != null && healthCheckPath.isNotEmpty) {
      final pathCopy = healthCheckPath;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          final target = File(pathCopy);
          final tmp = File('$pathCopy.tmp');
          target.parent.createSync(recursive: true);
          tmp.writeAsStringSync(
            jsonEncode({
              'ok': true,
              'version': kCurrentAppVersion,
              'build': kCurrentBuildNumber,
              'schemaVersion': Store.schemaVersion,
              'allProfilesCompatible': true,
              'pageReady': true,
              'locked': accounts.store == null,
              'pid': pid,
            }),
          );
          tmp.renameSync(target.path);
        } catch (_) {
          exit(22);
        }
        accounts.dispose();
        _instanceLock?.closeSync();
        exit(0);
      });
    }
  } catch (_) {
    _instanceLock?.closeSync();
    _instanceLock = null;
    runApp(const CompanionApp(startupError: '无法打开本地数据。请检查应用数据目录是否可写。'));
  }
}

class CompanionApp extends StatefulWidget {
  const CompanionApp({
    super.key,
    this.store,
    this.startupError,
    this.rollbackConflict,
    this.conflictRoot,
    this.lockRoot,
    this.themeController,
    this.updateService,
    this.installBarrier,
    this.initialUpdateFailedMessage,
    this.registerInstallHooks,
    this.catalog = const OpenAiCatalog(allowLoopback: kDebugMode),
    this.client = const OpenAiClient(allowLoopback: kDebugMode),
    this.vaultOverride,
  });
  final Store? store;
  final OpenAiCatalog catalog;
  final String? startupError;
  final RollbackDbConflict? rollbackConflict;
  final DataRoot? conflictRoot;
  final DataRoot? lockRoot;
  final ChatClient client;
  final FlutterSecureStorage? vaultOverride;
  final ThemeController? themeController;
  final LocalUpdateService? updateService;
  final ValueListenable<bool>? installBarrier;
  final String? initialUpdateFailedMessage;
  final void Function(
    Future<void> Function() onBeforeInstall,
    Future<void> Function() onInstallFailed,
  )? registerInstallHooks;

  @override
  State<CompanionApp> createState() => _CompanionAppState();
}

class _CompanionAppState extends State<CompanionApp> {
  ThemeController? _ownedTheme;
  ThemeController get _theme => widget.themeController ?? _ownedTheme!;

  @override
  void initState() {
    super.initState();
    if (widget.themeController == null) {
      _ownedTheme = ThemeController(storageDirectory: widget.store?.directory);
    }
  }

  @override
  void dispose() {
    _ownedTheme?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ThemeScope(
    controller: _theme,
    child: ListenableBuilder(
      listenable: _theme,
      builder: (_, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: '星澜 · Astralis',
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: companionTheme(_theme.palette),
        themeAnimationDuration: const Duration(milliseconds: 260),
        themeAnimationCurve: Curves.easeOutCubic,
        builder: (context, child) {
          final barrier = widget.installBarrier;
          if (barrier == null || child == null) {
            return child ?? const SizedBox.shrink();
          }
          return ValueListenableBuilder<bool>(
            valueListenable: barrier,
            builder: (_, locked, inner) => Stack(
              children: [
                AbsorbPointer(absorbing: locked, child: inner!),
                if (locked)
                  const Positioned.fill(
                    child: ColoredBox(
                      color: Color(0x8807101E),
                      child: Center(
                        child: Card(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 18,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                SizedBox(width: 12),
                                Text('正在安全准备安装更新，请稍候…'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            child: child,
          );
        },
        home: widget.store == null
            ? Scaffold(
                body: widget.rollbackConflict != null && widget.conflictRoot != null
                    ? Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 620),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: UpdateCenterPanel(
                              service: LocalUpdateService(
                                store: null,
                                dataRoot: widget.conflictRoot,
                                lockRoot: widget.lockRoot,
                                rollbackConflict: widget.rollbackConflict,
                              ),
                            ),
                          ),
                        ),
                      )
                    : Center(child: Text(widget.startupError ?? '应用无法打开。')),
              )
            : _Desktop(
                widget.store!,
                widget.client,
                widget.catalog,
                updateService: widget.updateService,
                initialUpdateFailedMessage: widget.initialUpdateFailedMessage,
                registerInstallHooks: widget.registerInstallHooks,
                vaultOverride: widget.vaultOverride,
              ),
      ),
    ),
  );
}

typedef _PendingEdit = ({
  MessageImpact impact,
  MessageActionConfirmation choice,
});

class _LiveTurn {
  _LiveTurn(this.partnerId, this.turn, this.input);
  final int partnerId;
  final Turn turn;
  final String input;
  late final bool brief = isBriefChat(input);
  final text = StringBuffer();
  final rawText = StringBuffer();
  final replyFilter = ReplyText();
  final checkpoint = Stopwatch()..start();
  StreamSubscription<String>? subscription;
  int? modelId;
  int? revision;
  bool regenerating = false;
  _PendingEdit? edit;
  Map<int, int>? revisedMemories;
  LocalTask? task;
  AutoTools? automatic;
  DeviceSession? device;
  String? progress;
}

class _Desktop extends StatefulWidget {
  const _Desktop(
    this.store,
    this.client,
    this.catalog, {
    this.updateService,
    this.initialUpdateFailedMessage,
    this.registerInstallHooks,
    this.vaultOverride,
  });
  final OpenAiCatalog catalog;
  final Store store;
  final ChatClient client;
  final LocalUpdateService? updateService;
  final String? initialUpdateFailedMessage;
  final FlutterSecureStorage? vaultOverride;
  final void Function(
    Future<void> Function() onBeforeInstall,
    Future<void> Function() onInstallFailed,
  )? registerInstallHooks;
  @override
  State<_Desktop> createState() => _DesktopState();
}

class _DesktopState extends State<_Desktop> {
  bool _folded = false;
  bool? _showContext;
  bool _recentOnly = false;
  bool _workshopMode = false;
  final _rpInspectCache = <int, RequestInspectSnapshot>{};
  bool _finding = false;
  String _filter = '';
  final _scaffold = GlobalKey<ScaffoldState>();
  final _input = TextEditingController();
  final _composeFocus = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _inspecting = <int>{};
  final _files = <int, List<String>>{};
  static const _drop = MethodChannel('companion/files');
  final _drafts = <int, String>{};
  final _live = <int, _LiveTurn>{};
  ChatFolder? _folder;
  Timer? _forgetFolder;
  void _rememberFolder(ChatFolder folder) {
    if (!mounted || folder.session != _sessionId) return;
    _forgetFolder?.cancel();
    setState(() => _folder = folder);
    _forgetFolder = Timer(const Duration(minutes: 10), () {
      if (mounted && _folder == folder) setState(() => _folder = null);
    });
  }

  final _preparing = <int, String>{};
  bool _installLocked = false;
  static bool _updateFailureShown = false;
  final _searchViews = <int, ChatSearchState>{};
  final _sentMemories = <int, Map<int, Map<int, int>>>{};
  final _expandedMemories = <int>{};
  int? _partnerId;
  int? _sessionId;
  int _messageLimit = 60;
  int _laterLimit = 60;
  bool _awayFromLatest = false;
  int? _messageAnchor;
  bool _anchorFromMemory = false;
  bool _anchorFromContact = false;
  final _expandedReplies = <int>{};
  final _seenMessages = <int, Set<int>>{};
  Timer? _redrawTimer;
  Store get _store => widget.store;
  late AppearancePrefs _appearance = _store.loadAppearance();

  static const _os = MethodChannel('companion/notifications');
  ProactiveScheduler? _proactive;
  bool _hidden = false;
  bool? _tray;
  int? _lastNotified;
  DateTime? _lastBanner;
  void _jumpContact(Record row) {
    final partner = row['partner_id'] as int,
        session = row['session_id'] as int;
    if (!_store.sessions(partner).any((r) => r['id'] == session)) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      _notice('新消息已放入收件箱。请先完成当前操作。');
      return;
    }
    _switch(partner, session);
    _store.seen(session);
    setState(() {});
    _positionMessages(message: row['message_id'] as int?, fromContact: true);
  }

  Future<void> _trayEvent(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'pause':
        _store.option('pause', 1);
        _syncContacts();
        setState(() {});
      case 'hidden':
        _hidden = true;
        _store.tools.cancel();
        for (final turn
            in _live.values
                .where(
                  (t) =>
                      t.task != null ||
                      t.device != null ||
                      t.automatic?.used == true,
                )
                .toList()) {
          _finish(turn, 'cancelled', '窗口已隐藏，电脑任务已停止。');
        }
      case 'visible':
        _hidden = false;
      case 'open':
        _hidden = false;
        final row = _store.inbox
            .where((r) => r['message_id'] == _lastNotified)
            .firstOrNull;
        if (row != null) _jumpContact(row);
    }
  }

  Future<void> _syncTray(bool on) async {
    _tray = on;
    try {
      final ok = await _os.invokeMethod<bool>('tray', on);
      if (on && ok != true) throw StateError('tray');
    } catch (_) {
      if (mounted && _tray == true) {
        _tray = false;
        _store.option('tray', 0);
        _notice('系统托盘不可用，关闭窗口后不会继续运行。');
      }
    }
  }

  void _syncContacts() {
    final cfg = _store.contactOptions;
    final tray = cfg['tray'] == 1;
    if (_tray != tray && (tray || _tray != null)) unawaited(_syncTray(tray));
    _proactive?.sync();
  }

  Future<void> _handleProactiveDelivered(ProactiveDelivery delivery) async {
    if (!mounted) return;
    final r = delivery.rule;
    final row = delivery.row;
    final text = delivery.text;
    final now = delivery.deliveredAt;
    final cfg = _store.contactOptions;
    final active =
        !_hidden &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true &&
        _partnerId == row['partner_id'];
    if (active &&
        row['session_id'] == _sessionId &&
        !_awayFromLatest &&
        _messageAnchor == null) {
      _store.seen(_sessionId!);
      _bottom(follow: true);
    }
    setState(() {});
    if (!active &&
        cfg['notify'] == 1 &&
        (_lastBanner == null ||
            now.difference(_lastBanner!) >= const Duration(minutes: 1))) {
      _lastNotified = row['message_id'] as int;
      _lastBanner = now;
      try {
        final sent = await _os.invokeMethod<bool>(
          'notify',
          cfg['preview'] == 1 && !_store.preference('privacy_mode')
              ? String.fromCharCodes('${r["name"]} · $text'.runes.take(120))
              : '伙伴给你发来一条消息',
        );
        if (sent != true && mounted) _notice('系统通知未送达，消息已保存在收件箱。');
      } catch (_) {
        if (mounted) _notice('系统通知不可用，消息已保存在收件箱。');
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _os.setMethodCallHandler(_trayEvent);
    _proactive = ProactiveScheduler(
      storeProvider: () => mounted ? _store : null,
      vault: widget.vaultOverride ?? vault,
      client: widget.client,
      onDelivered: (delivery) => unawaited(_handleProactiveDelivered(delivery)),
      onError: (_) {
        if (mounted) _notice('本次调度失败，请检查本地数据。');
      },
    );
    widget.registerInstallHooks?.call(
      () async {
        // P1 #7: Lock native chat, cancel all preparing sends (e.g. awaiting vault.read),
        // stop proactive scheduler, cancel tools, and finalize live turns.
        _installLocked = true;
        _preparing.clear();
        _proactive?.stop();
        _store.tools.cancel();
        for (final live in _live.values.toList()) {
          _finish(live, 'cancelled', '正在安装更新，对话已安全暂停。', redraw: true);
        }
        if (mounted) setState(() {});
      },
      () async {
        _installLocked = false;
        _proactive?.sync();
        if (mounted) setState(() {});
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final failMsg = widget.initialUpdateFailedMessage;
      if (failMsg != null && failMsg.isNotEmpty && !_updateFailureShown) {
        _updateFailureShown = true;
        unawaited(
          showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('更新未完成'),
              content: Text(failMsg),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          ),
        );
      }
      final accounts = ProfileHost.of(context);
      if (accounts != null &&
          !accounts.legacyImported &&
          accounts.legacy?.dbFile.existsSync() == true &&
          !_store.preference('migration_seen')) {
        _store.setPreference('migration_seen', true);
        unawaited(_settings(5));
      }
    });
    _syncContacts();
    _drop.setMethodCallHandler((call) async {
      if (!mounted ||
          _sessionId == null ||
          call.method != 'preview' ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _stage(_sessionId!, List<String>.from(call.arguments as List));
    });
    _scroll.addListener(() {
      final away = _scroll.hasClients && _scroll.position.extentAfter > 72;
      if (away != _awayFromLatest) setState(() => _awayFromLatest = away);
    });
  }

  @override
  void dispose() {
    _forgetFolder?.cancel();
    _proactive?.dispose();
    _preparing.clear();
    if (_tray == true) unawaited(_syncTray(false));
    _store.tools.cancel();
    _os.setMethodCallHandler(null);
    _drop.setMethodCallHandler(null);
    _redrawTimer?.cancel();
    for (final live in _live.values.toList()) {
      _finish(live, 'interrupted', '应用关闭，请重试。', redraw: false);
    }
    _input.dispose();
    _composeFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _switch(int? partner, int? session) {
    if (session != null) _store.seen(session);
    if (session == _sessionId && partner == _partnerId) return;
    _forgetFolder?.cancel();
    _folder = null;
    final oldTurn = _live[_sessionId];
    if (oldTurn != null && oldTurn.automatic?.used == true) {
      _finish(oldTurn, 'cancelled', '已离开会话，电脑任务已停止。');
    }
    if (_sessionId case final old?) {
      if (_input.text.isEmpty) {
        _drafts.remove(old);
      } else {
        _drafts[old] = _input.text;
      }
    }
    setState(() {
      _finding = false;
      _filter = '';
      _recentOnly = false;
      _partnerId = partner;
      _sessionId = session;
      _messageLimit = 60;
      _messageAnchor = null;
      _awayFromLatest = false;
      _input.text =
          _drafts.remove(session) ??
          (session == null ? '' : _store.draft(session));
    });
    _positionMessages();
    if (session != null) _focusComposer();
  }

  void _focusComposer() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _composeFocus.context != null) _composeFocus.requestFocus();
  });

  void _positionMessages({
    int? message,
    bool fromMemory = false,
    bool fromContact = false,
  }) {
    if (message == null) {
      if (_messageAnchor != null) {
        setState(() {
          _messageAnchor = null;
          _messageLimit = 60;
        });
      }
      _bottom();
      return;
    }
    final session = _sessionId;
    setState(() {
      _messageAnchor = message;
      _anchorFromMemory = fromMemory;
      _anchorFromContact = fromContact;
      _messageLimit = 60;
      _laterLimit = 60;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scroll.hasClients &&
          _sessionId == session &&
          _messageAnchor == message) {
        _scroll.jumpTo(0);
      }
    });
  }

  void _bottom({bool follow = false, int retries = 4}) {
    final session = _sessionId;
    final source = _messageAnchor;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          _sessionId != session ||
          _messageAnchor != source ||
          (follow && _awayFromLatest)) {
        return;
      }
      final newest = _scroll.position.maxScrollExtent;
      if ((_scroll.offset - newest).abs() <= 1) return;
      _scroll.jumpTo(newest);
      if (retries > 0) _bottom(follow: true, retries: retries - 1);
    });
  }

  void _openPartner(int id) {
    try {
      final sessions = _store.sessions(id);
      _switch(
        id,
        sessions.isEmpty ? _store.newSession(id) : sessions.first['id'] as int,
      );
    } catch (_) {
      _notice('无法打开伙伴的会话。');
    }
  }

  Future<void> _partnerForm([Record? partner]) async {
    final id = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PartnerForm(_store, partner: partner),
    );
    if (!mounted || id == null) return;
    if (partner == null) {
      _openPartner(id);
    } else {
      setState(() {});
    }
  }

  Future<void> _settings([int page = 0]) async {
    Record? destination;
    await showDialog<void>(
      context: context,
      builder: (_) => SystemSettings(
        _store,
        widget.client,
        widget.catalog,
        initialSection: page,
        updateService: widget.updateService,
        openContact: (r) => destination = r,
        changeContact: _syncContacts,
        appearanceChanged: () {
          if (mounted) setState(() => _appearance = _store.loadAppearance());
        },
      ),
    );
    if (mounted) {
      setState(() {});
      if (destination != null) _jumpContact(destination!);
    }
  }

  Future<void> _models(Record partner) async {
    final partnerId = partner['id'] as int;
    final id = await showDialog<int>(
      context: context,
      builder: (_) => ModelPicker(_store, partner['model_id'] as int?),
    );
    if (!mounted) return;
    if (id == -2) {
      await _settings();
      if (mounted &&
          _partnerId == partnerId &&
          _store.providers().any(
            (p) => p['enabled'] == 1 && p['active'] != 0,
          )) {
        await _models(_store.partner(partnerId)!);
      }
      return;
    }
    try {
      if (id != null) {
        _store.assignModel(partner['id'] as int, id == -1 ? null : id);
      }
      setState(() {});
    } catch (_) {
      _notice('配置已变化，请重新选择模型。');
    }
    _focusComposer();
  }

  Future<void> _memory(Record partner, {bool pending = false}) async {
    final link = await showDialog<({int session, int message})>(
      context: context,
      builder: (_) => MemoryPage(_store, partner, pendingOnly: pending),
    );
    if (!mounted) return;
    if (link != null) {
      _switch(partner['id'] as int, link.session);
      _positionMessages(message: link.message, fromMemory: true);
    } else {
      setState(() {});
    }
  }

  Future<void> _search(int partnerId) async {
    final result = await showDialog<({int session, int message})>(
      context: context,
      builder: (_) => ChatSearchDialog(
        store: _store,
        partnerId: partnerId,
        sessionId: _sessionId,
        saved: _searchViews.putIfAbsent(partnerId, ChatSearchState.new),
      ),
    );
    if (!mounted || result == null || _partnerId != partnerId) return;
    _switch(partnerId, result.session);
    _positionMessages(message: result.message);
  }

  Future<void> _saveMessage(Record partner, int session, int message) async {
    try {
      final id = partner['id'] as int;
      final candidate = _store.candidate(id, session, message);
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => MemoryForm(_store, id, memory: candidate),
      );
      if (confirmed == null && candidate['state'] == 'pending') {
        _notice('候选已保存在记忆页，待确认。');
      }
      if (mounted) setState(() {});
    } catch (_) {
      _notice('无法将该消息保存为记忆。');
    }
  }

  void _newSession(int partner) {
    try {
      _switch(partner, _store.newSession(partner));
    } catch (_) {
      _notice('无法新建会话。');
    }
  }

  Future<void> _deleteSession(int partner, int session) async {
    final confirmed = await confirmAction(
      context,
      '删除此会话？',
      '该会话的消息将被删除。已经保存的记忆会保留，并解除与这些消息的关联。',
    );
    if (!mounted || !confirmed) return;
    try {
      if (_live[session] case final live?) _finish(live, 'cancelled', '已取消。');
      _preparing.remove(session);
      _store.deleteSession(partner, session);
      _drafts.remove(session);
      _seenMessages.remove(session);
      _forgetSentMemories(session);
      if (_sessionId == session) {
        final next = _store.sessions(partner).firstOrNull;
        _input.clear();
        _switch(partner, next?['id'] as int?);
        _drafts.remove(session);
      } else {
        setState(() {});
      }
    } catch (_) {
      _notice('无法删除会话。');
    }
  }

  Future<void> _deletePartner(Record partner) async {
    final id = partner['id'] as int;
    final counts = _store.deletionCounts(id);
    final confirmed = await confirmAction(
      context,
      '删除「${partner['name']}」？',
      '将一起删除 ${counts.sessions} 个会话及其消息、${counts.memories} 条记忆和本地头像。',
    );
    if (!mounted || !confirmed) return;
    try {
      final sessions = _store.sessions(id);
      for (final row in sessions) {
        final session = row['id'] as int;
        if (_live[session] case final live?) _finish(live, 'cancelled', '已取消。');
        _preparing.remove(session);
        _drafts.remove(session);
      }
      _store.deletePartner(id);
      for (final row in sessions) {
        final sid = row['id'] as int;
        _forgetSentMemories(sid);
        _seenMessages.remove(sid);
      }
      _searchViews.remove(id);
      if (_partnerId == id) {
        _input.clear();
        _switch(null, null);
      } else {
        setState(() {});
      }
    } catch (_) {
      _notice('无法删除伙伴。');
    }
  }

  void _forgetSentMemories(int session) {
    if (_sentMemories.remove(session) case final sent?) {
      _expandedMemories.removeAll(sent.keys);
    }
  }

  void _saveDraft(int session, String text) {
    try {
      _store.saveDraft(session, text);
    } catch (_) {
      _notice('草稿未写入本地，请检查可用空间。');
    }
  }

  Future<void> _pickFiles(int session) async {
    try {
      final files = await openFiles();
      if (mounted && _sessionId == session) {
        _stage(session, files.map((f) => f.name));
      }
    } catch (_) {
      _notice('无法选择文件。');
    }
  }

  void _stage(int session, Iterable<String> names) {
    final list = names
        .map(p.windows.basename)
        .where((n) => n.isNotEmpty)
        .take(8);
    if (list.isEmpty) return;
    setState(
      () => _files[session] = {...?_files[session], ...list}.take(8).toList(),
    );
    _notice('附件仅预览文件名，不读取或发送文件内容。');
  }

  void _sendNow() {
    final session = _sessionId;
    if (_live.containsKey(session) || _preparing.containsKey(session)) {
      _notice('伙伴正在回复，按 Ctrl + Enter 可加入队列。');
      return;
    }
    final input = _input.text.trim();
    final intent = reminderFrom(input, DateTime.now())?.kind == 'remind'
        ? null
        : interactiveIntent(input);
    if (intent != null && session != null && _partnerId != null) {
      unawaited(_useDevice(intent, _partnerId!, session, fromChat: true));
      return;
    }
    _send();
  }

  void _enqueue() {
    final session = _sessionId, partner = _partnerId;
    if (session == null || partner == null || _input.text.trim().isEmpty) {
      return;
    }
    if (_live[session]?.regenerating == true) {
      _notice('请等重新生成完成，输入已保留。');
      return;
    }
    final reminder = reminderFrom(_input.text.trim(), DateTime.now());
    if (reminder?.kind == 'remind' || reminder?.direct == true) {
      _notice('定时提醒请直接按 Enter 创建，输入已保留。');
      return;
    }
    try {
      _store.enqueue(session, _input.text);
      _input.clear();
      _drafts.remove(session);
      _files.remove(session);
      setState(() {});
      _drain(partner, session);
      _focusComposer();
    } on ArgumentError catch (e) {
      _notice(e.message.toString());
    } catch (_) {
      _notice('加入队列失败，输入已保留。');
    }
  }

  Future<void> _openQueue(int partner, int session) async {
    _inspecting.add(session);
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => QueueDialog(_store, session, partner),
      );
    } finally {
      _inspecting.remove(session);
      if (mounted) {
        setState(() {});
        _drain(partner, session);
      }
    }
  }

  void _drain(int partner, int session) {
    if (!mounted ||
        _inspecting.contains(session) ||
        _live.containsKey(session) ||
        _preparing.containsKey(session) ||
        _store.paused(session)) {
      return;
    }
    final first = _store.waiting(session).firstOrNull;
    if (first == null) return;
    final modelId = first['model_id'] as int?;
    if (modelId == null ||
        _store.partner(partner)?['model_id'] != modelId ||
        _store.model(modelId) == null) {
      _store.pause(session, true);
      setState(() {});
      if (session == _sessionId) _notice('队列已暂停，请选择模型后确认继续。');
      return;
    }
    unawaited(_send(null, first, partner));
  }

  Future<void> _useDevice(
    Capability capability,
    int partner,
    int session, {
    bool fromChat = false,
  }) async {
    if (_hidden ||
        _live.containsKey(session) ||
        _preparing.containsKey(session)) {
      _notice('请等本轮回复完成。');
      return;
    }
    if (_store.isRpSession(session)) {
      _notice('剧本会话已硬隔离电脑与设备工具。');
      return;
    }
    final runtime = _store.tools;
    if (!runtime.enabledFor(partner, capability)) {
      _notice('请在系统和伙伴权限中开启${capability.title}。');
      await _settings(2);
      return;
    }
    final d = runtime.device(
      partner,
      capability,
      (target, impact, stop) =>
          approveLocal(context, _store, partner, target, impact, stop),
    );
    final modelId = _store.partner(partner)?['model_id'] as int?;
    final model = modelId == null ? null : _store.model(modelId);
    final input = _input.text.trim();
    try {
      if (capability == Capability.mic) {
        final original = _input.value;
        final words = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => VoicePanel(d),
        );
        if (words != null &&
            mounted &&
            _sessionId == session &&
            _input.text == original.text) {
          final range = fromChat
              ? TextSelection(baseOffset: 0, extentOffset: original.text.length)
              : original.selection.isValid
              ? original.selection
              : TextSelection.collapsed(offset: original.text.length);
          _input.value = TextEditingValue(
            text: original.text.replaceRange(range.start, range.end, words),
            selection: TextSelection.collapsed(
              offset: range.start + words.length,
            ),
          );
          _saveDraft(session, _input.text);
          _focusComposer();
        }
        return;
      }
      final data = await showDialog<DeviceView>(
        context: context,
        barrierDismissible: false,
        builder: (_) => DevicePanel(
          d,
          model,
          input,
          fromChat: fromChat,
          initialUrl: fromChat && capability == Capability.browser
              ? typedUrl(input)
              : null,
        ),
      );
      if (data != null &&
          mounted &&
          d.valid &&
          _sessionId == session &&
          input == _input.text.trim() &&
          _store.partner(partner)?['model_id'] == modelId) {
        await _send(null, null, null, null, data);
      }
    } finally {
      if (_live[session]?.device != d) d.stop();
      if (mounted) setState(() {});
    }
  }

  Future<void> _changeMessage(
    int partner,
    int session,
    Record row, {
    required bool edit,
  }) async {
    final id = row['id'] as int;
    bool available() =>
        mounted &&
        _sessionId == session &&
        _partnerId == partner &&
        !_preparing.containsKey(session) &&
        !_live.containsKey(session);
    if (!available()) return;
    try {
      final impact = edit
          ? _store.editTurnImpact(partner, session, id)
          : _store.deleteImpact(partner, session, id);
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      final result = await showMessageImpactDialog(
        context,
        impact: impact,
        initialUserBody: edit ? _store.userText(partner, session, id) : null,
      );
      if (result == null || !available()) return;
      if (edit) {
        if (result.editedUserBody!.length > 20000) {
          _notice('消息最多 20000 个字符。');
          return;
        }
        await _send(row, null, null, null, null, true, (
          impact: impact,
          choice: result,
        ));
        return;
      }
      _store.deleteMessage(
        partner,
        session,
        id,
        expectedImpact: impact,
        linkedPlanAction: result.linkedPlanAction,
      );
      setState(() {
        _sentMemories[session]?.remove(id);
        _expandedMemories.remove(id);
        _expandedReplies.remove(id);
        _seenMessages[session]?.remove(id);
        _searchViews.remove(partner);
      });
      if (_messageAnchor == id) _positionMessages();
    } on StaleMessageImpactException catch (e) {
      if (mounted) _notice(e.message);
    } catch (_) {
      if (mounted) _notice('无法修改这条消息，请重新核对。');
    }
  }

  Future<void> _send([
    Record? retry,
    Record? queued,
    int? owner,
    LocalTask? task,
    DeviceView? view,
    bool regenerate = false,
    _PendingEdit? edit,
  ]) async {
    final partner = owner ?? _partnerId;
    final session = queued?['session_id'] as int? ?? _sessionId;
    if (_installLocked || ProfileHost.of(context)?.updateInstallLocked == true) {
      _notice('正在准备安装更新，请稍候…');
      return;
    }
    if (partner == null ||
        session == null ||
        _live.containsKey(session) ||
        _preparing.containsKey(session)) {
      return;
    }
    if (task != null &&
        (task.partner != partner || !_store.tools.valid(task))) {
      _notice('任务授权已变化，请重新选择。');
      return;
    }
    final row = _store.partner(partner);
    if (row == null) return;
    final input = queued?['body'] as String? ?? _input.text.trim();
    final isRpSessionEarly = _store.isRpSession(session);
    final shared = RegExp(r'^所有伙伴都记住\s*[:：，,]?\s*([\s\S]*)$').firstMatch(input);
    if (!isRpSessionEarly && retry == null && shared != null) {
      if (row['memory_isolated'] != 0) {
        _notice('当前伙伴已隔离。可在系统设置中单独新增共享记忆。');
        return;
      }
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => MemoryForm.shared(
          _store,
          fromPartner: partner,
          initialBody: shared.group(1)!.trim(),
        ),
      );
      if (!mounted || saved != true) return;
      if (_sessionId == session && _input.text.trim() == input) _input.clear();
      _drafts.remove(session);
      _saveDraft(session, '');
      _store.quote(session, null);
      _notice('已保存到共享总记忆。');
      return;
    }
    if (!isRpSessionEarly &&
        retry == null &&
        task == null &&
        queued == null &&
        view == null) {
      final at = DateTime.now();
      final request = reminderFrom(input, at);
      if (request != null && (request.kind == 'remind' || request.direct)) {
        final cfg = _store.contactOptions;
        if (cfg['enabled'] != 1 ||
            cfg[request.kind] != 1 ||
            _store.silenced(partner)) {
          _notice('${contactLabels[request.kind]}尚未开启，输入已保留。');
          await _settings(3);
          return;
        }
        try {
          final receipt = _store.createFromChat(partner, session, input, at);
          _input.clear();
          _drafts.remove(session);
          _saveDraft(session, '');
          setState(() {});
          _bottom();
          if (!request.direct) {
            await _settings(3);
          } else {
            _notice(receipt);
          }
        } catch (_) {
          _notice('未能创建提醒，请核对输入。');
        }
        return;
      }
    }
    if (!isRpSessionEarly &&
        retry == null &&
        task == null &&
        view == null &&
        memoryInstruction(input) != null) {
      try {
        final scope = _folder?.active(_store.tools, partner, session) == true
            ? _folder
            : null;
        _store.writeMemoryTurn(
          partner,
          session,
          input,
          queuedId: queued?['id'] as int?,
          activeDirectory: scope?.root,
          entries: scope?.names ?? const [],
        );
        if (queued == null) {
          _input.clear();
          _drafts.remove(session);
          _files.remove(session);
          _saveDraft(session, '');
        }
        setState(() {});
        if (_sessionId == session) _bottom();
        scheduleMicrotask(() => _drain(partner, session));
      } catch (_) {
        _notice('记忆写入失败，消息已保留。');
        if (queued != null) _store.pause(session, true);
      }
      return;
    }
    final modelId = row['model_id'] as int?;
    final model = modelId == null ? null : _store.model(modelId);
    if (model == null) {
      if (modelId != null) _notice('供应商或模型不可用，请重新选择。');
      await _models(row);
      return;
    }
    if (retry == null && input.isEmpty) return;
    if (retry == null && input.length > 20000) {
      _notice('消息最多 20000 个字符。');
      return;
    }
    final attempt = newReference();
    setState(() => _preparing[session] = attempt);
    _LiveTurn? live;
    try {
      final reference = model['secret_ref'] as String;
      final base = model['base'] as String;
      final target = completionUrl(base, allowLoopback: kDebugMode);
      final secret =
          await (widget.vaultOverride ?? vault).read(
            key: _store.dataRoot.secretKey(reference),
          ) ??
          '';
      if (!mounted ||
          _installLocked ||
          ProfileHost.of(context)?.updateInstallLocked == true ||
          _preparing[session] != attempt) {
        return;
      }
      if (queued != null &&
          (_inspecting.contains(session) || _store.paused(session))) {
        return;
      }
      final latest = _store.model(modelId!);
      if (latest == null ||
          latest['secret_ref'] != reference ||
          latest['base'] != base ||
          _store.partner(partner)?['model_id'] != modelId) {
        _notice('模型配置已变化，请重新发送。');
        return;
      }
      if (secret.isEmpty && target.scheme == 'https') {
        throw const ChatProblem('auth', '缺少凭据，请在系统设置中更新供应商。');
      }
      final turn = regenerate
          ? _store.revisionTurn(
              partner,
              session,
              edit?.impact.baseline.pairedAssistantId ?? retry!['id'] as int,
            )
          : retry == null
          ? _store.beginTurn(
              partner,
              session,
              input,
              queuedId: queued?['id'] as int?,
            )
          : _store.retryTurn(partner, session, retry['id'] as int);
      final turnInput =
          edit?.choice.editedUserBody ??
          (retry == null
              ? input
              : _store.userText(partner, session, turn.userId));
      final isRp = _store.isRpSession(session);
      final activeView = isRp ? null : view;
      final activeTask = isRp ? null : task;
      final current = _LiveTurn(partner, turn, turnInput)
        ..regenerating = regenerate
        ..edit = edit
        ..device = activeView?.device
        ..task = activeTask
        ..modelId = modelId
        ..revision = _store.analysisRevision(partner);
      live = current;
      _live[session] = current;
      if (retry == null && queued == null) {
        if (_store.draft(session).trim() == input) _saveDraft(session, '');
        _files.remove(session);
        if (_drafts[session]?.trim() == input) _drafts.remove(session);
        if (_sessionId == session &&
            _messageAnchor == null &&
            _awayFromLatest) {
          _messageLimit += 2;
        }
        if (_sessionId == session && _input.text.trim() == input) {
          _input.clear();
        }
      } else if (retry != null && !regenerate) {
        _sentMemories[session]?.remove(turn.assistantId);
        _expandedMemories.remove(turn.assistantId);
      }
      final memories = isRp ? <Record>[] : _store.recallMemories(partner);
      if (!isRp && edit != null) {
        final affected = {
          for (final m in edit.impact.turnMemories) m.id,
          for (final c in edit.impact.sharedCopies) -c.sharedId,
        };
        memories.removeWhere((m) => affected.contains(m['id']));
      }
      final quote = isRp ? null : _store.quotedContext(session, turn.userId);
      final rpBuilt = isRp
          ? () {
              final ctx = _store.resolveRpContext(session);
              final b = _store.rpBinding(session);
              final schema = _store.rpVarSchemas(b?['character_id'] as int?);
              final shared = ctx.allowSharedMemory
                  ? _store.sharedMemoriesForPartner(partner)
                  : const <Record>[];
              return assembleRpPrompt(
                character: ctx.character,
                worldbookEntries: ctx.entries,
                scanDepth: (ctx.worldbook?['scan_depth'] as int?) ?? 6,
                worldbookBudget: (ctx.worldbook?['token_budget'] as int?) ?? 1500,
                preset: ctx.preset,
                personaRow: ctx.persona,
                input: turnInput,
                history: _store.history(partner, session, turn.userId),
                window: model['window'] as int,
                varSchema: schema,
                varState: _store.rpVarState(session),
                sharedMemories: shared,
                storySummaries: _store.rpStorySummaries(session),
                allowSharedMemory: ctx.allowSharedMemory,
              );
            }()
          : null;
      if (rpBuilt != null) {
        _rpInspectCache[session] = rpBuilt.inspect;
      }
      final prompt = rpBuilt != null
          ? (messages: rpBuilt.messages, memoryIds: const <int>[])
          : assemblePrompt(
              quote: quote,
              profile: persona(row),
              now: DateTime.now(),
              portrait:
                  _store.profiles(partner).firstOrNull?['body'] as String? ?? '',
              input: turnInput,
              history: _store.history(partner, session, turn.userId),
              precedingContact: _store.precedingContact(
                partner,
                session,
                turn.userId,
              ),
              memories: memories,
              window: model['window'] as int,
            );
      final sentVersions = {
        for (final id in prompt.memoryIds)
          id: _memoryVersion(
            memories.firstWhere((memory) => memory['id'] == id),
          ),
      };
      void recordMemories() {
        if (!mounted || _live[session] != current) return;
        if (regenerate) {
          current.revisedMemories = sentVersions;
          return;
        }
        final sent = _sentMemories.putIfAbsent(session, () => {});
        setState(() => sent[turn.assistantId] = sentVersions);
        if (_sessionId == session && _messageAnchor == null) {
          _bottom(follow: true);
        }
      }

      final client = widget.client;
      final Stream<String> reply;
      if (activeView != null) {
        if (client is! OpenAiClient ||
            !activeView.device.valid ||
            activeView.device.partner != partner) {
          throw const ChatProblem('tool', '本次任务授权已失效。');
        }
        if (estimatePrompt(prompt.messages) +
                utf8.encode(activeView.request.contextData ?? '').length +
                700 >
            (model['window'] as int)) {
          throw const ChatProblem('context', '资料较长，请精简后重新分享或选择更大的上下文窗口。');
        }
        current.progress = activeView.device.capability == Capability.commands
            ? '本轮命令行任务 · 可随时停止'
            : '本轮分享 · ${activeView.device.capability.title}';
        reply = client.stream(
          base: base,
          model: model['model'] as String,
          secret: secret,
          messages: prompt.messages,
          onAccepted: recordMemories,
          task: activeView.request,
        );
      } else if (activeTask != null) {
        if (client is! OpenAiClient) {
          throw const ChatProblem('tool', '模型客户端不支持工具调用。');
        }
        void report(String text) {
          if (mounted && _live[session] == current) {
            setState(() => current.progress = text);
          }
        }

        report('本轮工具 · ${activeTask.title}');
        reply = client.stream(
          base: base,
          model: model['model'] as String,
          secret: secret,
          messages: prompt.messages,
          onAccepted: recordMemories,
          task: NativeToolRequest(
            activeTask.definitions,
            (name, args) async {
              final value = await _store.tools.execute(
                activeTask,
                turn.assistantId,
                name,
                args,
                report: report,
                approve: (target, stop) => approveLocal(
                  context,
                  _store,
                  partner,
                  target,
                  '只读结果将发送至 ${model['name']} · ${model['model']}',
                  stop,
                ),
              );
              final room =
                  (model['window'] as int) -
                  estimatePrompt(prompt.messages) -
                  1100;
              if (room < 60) {
                throw const ChatProblem('context', '剩余上下文不足，请新建会话后再试。');
              }
              return String.fromCharCodes(value.runes.take(room ~/ 4));
            },
            () =>
                mounted &&
                _live[session] == current &&
                _store.tools.valid(activeTask),
          ),
        );
      } else if (!isRp &&
          client is OpenAiClient &&
          quote == null &&
          queued == null &&
          retry == null &&
          !_hidden &&
          _sessionId == session) {
        final automatic = AutoTools(
          _store,
          partner,
          turn,
          model,
          turnInput,
          previous: _folder,
          current: () =>
              mounted &&
              !_hidden &&
              _sessionId == session &&
              _live[session] == current,
          report: (message) {
            if (mounted && _live[session] == current) {
              setState(() => current.progress = message);
            }
          },
          approve: (target, impact, stop) =>
              approveLocal(context, _store, partner, target, impact, stop),
          remember: _rememberFolder,
          budget:
              (model['window'] as int) - estimatePrompt(prompt.messages) - 1024,
        );
        current.automatic = automatic;
        final request = await automatic.prepare();
        if (!mounted || _live[session] != current) return;
        reply = client.stream(
          base: base,
          model: model['model'] as String,
          secret: secret,
          messages: prompt.messages,
          onAccepted: recordMemories,
          task: request,
        );
      } else {
        reply = client is OpenAiClient && rpBuilt != null
            ? client.stream(
                base: base,
                model: model['model'] as String,
                secret: secret,
                messages: prompt.messages,
                onAccepted: recordMemories,
                extraParams: rpBuilt.safeParams,
                preserveStatePatch: true,
              )
            : client.stream(
                base: base,
                model: model['model'] as String,
                secret: secret,
                messages: prompt.messages,
                onAccepted: recordMemories,
              );
      }
      current.subscription = reply.listen(
        (text) => _fragment(current, text),
        onError: (Object error) => _finish(
          current,
          'failed',
          error is ChatProblem ? error.message : '模型请求失败，请重试。',
        ),
        onDone: () => _finish(current, 'complete', null),
        cancelOnError: true,
      );
      if (retry == null &&
          _sessionId == session &&
          !_awayFromLatest &&
          _messageAnchor == null) {
        _bottom();
      }
    } catch (error) {
      final message = switch (error) {
        ChatProblem() => error.message,
        LocalFailure() => error.message,
        DeviceFailure() => error.message,
        _ => '无法发送消息，请检查模型配置和本地存储。',
      };
      if (live == null) {
        _notice(message);
      } else {
        _finish(live, 'failed', message);
      }
    } finally {
      if (mounted && _preparing[session] == attempt) {
        if (live == null && _store.waiting(session).isNotEmpty) {
          _store.pause(session, true);
        }
        setState(() => _preparing.remove(session));
      }
    }
  }

  void _fragment(_LiveTurn live, String text) {
    if (!mounted || _live[live.turn.sessionId] != live) return;
    live.rawText.write(text);
    final visible = live.replyFilter.add(text);
    if (visible.isNotEmpty) live.text.write(visible);
    if (live.brief || live.regenerating) return;
    if (live.checkpoint.elapsedMilliseconds >= 350) {
      try {
        _store.checkpoint(live.partnerId, live.turn, live.text.toString());
        live.checkpoint.reset();
      } catch (_) {
        _finish(live, 'failed', '本地存储写入失败。');
        return;
      }
    }
    if (_redrawTimer?.isActive ?? false) return;
    _redrawTimer = Timer(const Duration(milliseconds: 44), () {
      if (!mounted) return;
      setState(() {});
      if (_sessionId == live.turn.sessionId && _messageAnchor == null) {
        _bottom(follow: true);
      }
    });
  }

  void _finish(
    _LiveTurn live,
    String state,
    String? reason, {
    bool redraw = true,
  }) {
    if (_live[live.turn.sessionId] != live) return;
    _live.remove(live.turn.sessionId);
    live.task?.cancel();
    live.automatic?.stop();
    live.device?.stop();
    unawaited(live.subscription?.cancel());
    try {
      final tail = live.replyFilter.finish();
      if (tail.isNotEmpty) live.text.write(tail);
      final visibleBody = live.text.toString();
      final body = live.rawText.toString();
      final rejected =
          state == 'complete' && isStrayCodeReply(live.input, visibleBody);
      if (live.regenerating) {
        if (state == 'complete' && !rejected && visibleBody.trim().isNotEmpty) {
          if (live.edit case final edit?) {
            _store.commitEditedTurn(
              live.partnerId,
              live.turn.sessionId,
              live.turn.userId,
              expectedImpact: edit.impact,
              newUserBody: live.input,
              newAssistantBody: body,
              actualModelId: live.modelId,
              linkedPlanAction: edit.choice.linkedPlanAction,
            );
            _expandedMemories.remove(live.turn.assistantId);
            _expandedReplies.remove(live.turn.assistantId);
            _searchViews.remove(live.partnerId);
          } else {
            _store.revise(
              live.partnerId,
              live.turn,
              body: body,
              model: live.modelId,
            );
          }
          final sent = _sentMemories.putIfAbsent(live.turn.sessionId, () => {});
          sent[live.turn.assistantId] = live.revisedMemories ?? {};
        } else if (redraw) {
          _notice('重新生成未完成，已保留原回复。');
        }
        if (mounted && redraw) setState(() {});
        return;
      }
      _store.finish(
        live.partnerId,
        live.turn,
        rejected || (live.brief && state != 'complete') ? '' : body,
        rejected ? 'failed' : state,
        ordinaryModel:
            live.task == null &&
                live.device == null &&
                live.automatic?.used != true
            ? live.modelId
            : null,
        error: rejected ? '这次回复偏离了闲聊内容，可以重试。' : reason,
      );
      if (state == 'complete' && !rejected) {
        if (_store.isRpSession(live.turn.sessionId)) {
          try {
            final turnRow = _store
                .messages(live.partnerId, live.turn.sessionId, limit: 10)
                .where((m) => m['id'] == live.turn.assistantId)
                .firstOrNull;
            final turnId = (turnRow?['turn_id'] as int?) ?? live.turn.assistantId;
            _store.applyRpTurnVariables(
              sessionId: live.turn.sessionId,
              turnId: turnId,
              rawReply: body,
            );
            _store.maybeCompressRpSummary(live.turn.sessionId);
          } catch (_) {}
        } else {
          final allowProactive = live.task == null && live.automatic?.used != true;
          final expectedRev = live.revision;
          try {
            final msg = runOrdinaryTurnSyncHooks(
              store: _store,
              partnerId: live.partnerId,
              turn: live.turn,
              userInput: live.input,
              allowProactiveSuggestion: allowProactive,
            );
            if (msg != null && mounted) _notice(msg);
          } catch (_) {
            if (allowProactive && mounted) _notice('未能保存提醒建议。');
          }
          if (expectedRev != null) {
            unawaited(
              runSemanticMemoryLearning(
                store: _store,
                partnerId: live.partnerId,
                turn: live.turn,
                userInput: live.input,
                modelId: live.modelId,
                expectedRevision: expectedRev,
                vault: vault,
                client: widget.client,
                isStillValid: () => mounted,
                onLearned: () {
                  if (mounted && _partnerId == live.partnerId) setState(() {});
                },
                onError: (notice) {
                  if (mounted && _partnerId == live.partnerId) _notice(notice);
                },
              ),
            );
          }
        }
        scheduleMicrotask(() => _drain(live.partnerId, live.turn.sessionId));
      } else if (_store.waiting(live.turn.sessionId).isNotEmpty) {
        _store.pause(live.turn.sessionId, true);
      }
    } on StaleMessageImpactException catch (e) {
      if (redraw) _notice(e.message);
    } catch (_) {
      if (redraw) {
        _notice(live.regenerating ? '无法保存新版本，已保留原回复。' : '无法写入回复状态，请检查磁盘后重新启动。');
      }
    }
    if (mounted && redraw) {
      setState(() {});
      if (_sessionId == live.turn.sessionId && _messageAnchor == null) {
        _bottom(follow: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final partner = _partnerId == null ? null : _store.partner(_partnerId!);
    final id = partner?['id'] as int?;
    final sessions = id == null ? const <Record>[] : _store.sessions(id);
    final partners = _store.partners();
    final recent =
        partners.where((row) => row['recent_text'] != null).firstOrNull ??
        partners.firstOrNull;
    final screen = MediaQuery.sizeOf(context).width;
    final narrow = screen < 790;
    final sidebarWidth = narrow
        ? 0.0
        : _folded
        ? 66.0
        : screen < 940
        ? 230.0
        : 266.0;
    final showContext =
        partner != null &&
        screen - sidebarWidth >= 900 &&
        (_showContext ?? false);
    final readingWidth = screen - sidebarWidth - (showContext ? 264 : 0);
    final sidebar = _sidebar(partners, sessions, partner, narrow);
    return CallbackShortcuts(
      bindings: {
        if (id != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
              _search(id),
          const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
              _newSession(id),
        },
      },
      child: Scaffold(
        key: _scaffold,
        drawer: narrow && partners.isNotEmpty
            ? Drawer(width: 295, child: sidebar)
            : null,
        body: SafeArea(
          child: NightSky(
            chat: partner != null,
            child: Row(
              children: [
                if (!narrow && partners.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 2, 10),
                    child: AnimatedContainer(
                      duration: motionDuration(context),
                      curve: motionCurve,
                      width: sidebarWidth,
                      child: _folded ? _miniRail(partner) : sidebar,
                    ),
                  ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: motionDuration(context),
                    switchInCurve: motionCurve,
                    switchOutCurve: Curves.easeInCubic,
                    child: partner == null
                        ? KeyedSubtree(
                            key: const ValueKey('home'),
                            child: _welcome(recent, narrow),
                          )
                        : KeyedSubtree(
                            key: const ValueKey('chat'),
                            child: Column(
                              children: [
                                _header(
                                  partner,
                                  narrow,
                                  readingWidth,
                                  showContext,
                                  screen - sidebarWidth >= 900,
                                ),
                                Expanded(child: _conversation(partner)),
                              ],
                            ),
                          ),
                  ),
                ),
                if (showContext)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 10, 10, 10),
                    child: SizedBox(
                      width: 264,
                      child: _contextPanel(
                        partner,
                        () => setState(() => _showContext = false),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  late bool _privacy = _store.preference('privacy_mode');
  void _preference(String key, bool value) {
    _store.setPreference(key, value);
    setState(() {
      if (key == 'privacy_mode') _privacy = value;
    });
  }

  String _greeting(DateTime now) {
    final minutes = now.hour * 60 + now.minute;
    if (minutes >= 5 * 60 && minutes <= 11 * 60 + 29) {
      return '早安 · 新的一天从星光开始';
    }
    if (minutes >= 11 * 60 + 30 && minutes <= 13 * 60 + 59) {
      return '午安 · 忙碌间隙也记得歇一歇';
    }
    if (minutes >= 14 * 60 && minutes <= 17 * 60 + 59) {
      return '下午好 · 随时可以聊聊此刻的想法';
    }
    if (minutes >= 18 * 60 && minutes <= 22 * 60 + 59) {
      return '晚上好 · 银河亮起来了';
    }
    return '夜深了 · 早点休息，我一直都在';
  }

  Widget _guide(Record? profile, {bool inChat = false}) {
    final step = _store.onboardingStep(profile);
    if (step > 3) return const SizedBox.shrink();
    if (_store.preference('onboarding_skipped')) {
      if (inChat) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: glassCard(color: const Color(0x8A081529), radius: 24),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const StatusPulseDot(color: accent, size: 6),
              const SizedBox(width: 8),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _preference('onboarding_skipped', false),
                child: Text('继续完成配置（还差 ${4 - step} 步）'),
              ),
            ],
          ),
        ),
      );
    }
    final id = profile?['id'] as int?;
    final modelId = profile?['model_id'] as int?;
    final model = modelId == null ? null : _store.model(modelId);
    final ready = id != null && model != null;
    final count = ready
        ? Capability.values.where((c) => _store.tools.enabledFor(id, c)).length
        : 0;
    if (inChat && ready) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: chatWidth),
            child: GlassSurface(
              radius: 16,
              blur: 14,
              color: const Color(0xAD08162C),
              edge: hairlineStrong,
              padding: const EdgeInsets.fromLTRB(16, 13, 14, 13),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        editorialEyebrow('准备就绪 · 第 3 步', dot: true),
                        const Spacer(),
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            foregroundColor: muted,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () =>
                              _preference('onboarding_skipped', true),
                          child: const Text('稍后再说'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: glassCard(
                            color: const Color(0x66040D1E),
                            radius: 20,
                          ),
                          child: Text(
                            '${model["model"]} · 已开启 $count 项电脑能力',
                            style: caption.copyWith(color: ink),
                          ),
                        ),
                        if (count > 0)
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              shape: const StadiumBorder(),
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                setState(() => _store.chatOnly(id)),
                            child: const Text('仅聊天'),
                          ),
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _permissions(id),
                          child: const Text('查看权限'),
                        ),
                        FilledButton(
                          style: primaryPill.copyWith(
                            minimumSize: const WidgetStatePropertyAll(
                              Size(0, 34),
                            ),
                            padding: const WidgetStatePropertyAll(
                              EdgeInsets.symmetric(horizontal: 16),
                            ),
                          ),
                          onPressed: () =>
                              _preference('onboarding_confirmed', true),
                          child: const Text('开始聊天'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final steps = ['创建伙伴', '接入模型', '开始聊天'];
    return Padding(
      padding: EdgeInsets.only(top: inChat ? 12 : 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          decoration: glassCard(
            color: const Color(0x96071429),
            radius: 16,
            edge: hairline,
          ),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, label) in steps.indexed)
                Builder(
                  builder: (_) {
                    final done = step > i + 1;
                    final current = step == i + 1;
                    VoidCallback? tap;
                    if (current && i == 0) tap = () => _partnerForm();
                    if (current && i == 1) tap = () => _settings(0);
                    final chip = AnimatedContainer(
                      duration: motionDuration(context),
                      curve: motionCurve,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: current
                            ? glassSelected
                            : done
                            ? const Color(0x168CD8FF)
                            : const Color(0x0BFFFFFF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: current
                              ? const Color(0x708CD8FF)
                              : done
                              ? const Color(0x368CD8FF)
                              : hairline,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            done ? '✓' : '0${i + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: done || current ? accent : subtle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: current
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: current
                                  ? ink
                                  : done
                                  ? const Color(0xFFD6E9FF)
                                  : muted,
                            ),
                          ),
                        ],
                      ),
                    );
                    return tap == null
                        ? chip
                        : InkWell(
                            borderRadius: BorderRadius.circular(20),
                            onTap: tap,
                            child: chip,
                          );
                  },
                ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: muted,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _preference('onboarding_skipped', true),
                child: const Text('稍后再说'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _welcome(Record? recent, bool narrow) {
    final pal = CompanionPalette.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    final unread = _store.unread;
    final recentText = recent?['recent_text'] as String?;
    return Stack(
      children: [
        Positioned(
          top: 20,
          right: 24,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if ((recent == null || narrow) && ProfileHost.of(context) != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _accountButton(
                    ProfileHost.of(context)!,
                    compact: true,
                  ),
                ),
              if (themeCtrl != null && (recent == null || narrow)) ...[
                GlassSurface(
                  radius: 25,
                  blur: 16,
                  color: pal.composerGlass,
                  edge: pal.hairlineStrong,
                  child: Material(
                    type: MaterialType.transparency,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: SizedBox(
                        width: 196,
                        child: BloomPaletteBar(controller: themeCtrl),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              GlassSurface(
                radius: 25,
                blur: 16,
                color: pal.composerGlass,
                edge: pal.hairlineStrong,
                child: Material(
                  type: MaterialType.transparency,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: IconButton(
                          isSelected: _privacy,
                          tooltip: _privacy ? '关闭隐私模式' : '开启隐私模式',
                          onPressed: () =>
                              _preference('privacy_mode', !_privacy),
                          icon: Icon(
                            _privacy ? LucideIcons.eyeOff : LucideIcons.eye,
                            size: 17,
                          ),
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 16,
                        color: pal.hairlineStrong,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          shape: const StadiumBorder(),
                          side: BorderSide.none,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: Colors.transparent,
                          foregroundColor: unread > 0 ? pal.warmGold : pal.ink,
                        ),
                        onPressed: _settings,
                        icon: unread > 0
                            ? StatusPulseDot(color: pal.warmGold, size: 7)
                            : const Icon(LucideIcons.settings, size: 17),
                        label: unread == 0
                            ? const Text('系统设置')
                            : Text('系统设置 · $unread 条未读'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (recent == null || narrow)
          Positioned(
            top: 24,
            left: 28,
            child: Row(
              children: [
                if (recent != null)
                  IconButton(
                    tooltip: '伙伴和会话',
                    onPressed: () => _scaffold.currentState!.openDrawer(),
                    icon: const Icon(LucideIcons.menu),
                  ),
                const CompanionBrand(),
              ],
            ),
          ),
        Positioned.fill(
          top: 72,
          child: Align(
            alignment: const Alignment(-1, -.28),
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: narrow ? 32 : 84,
                vertical: 18,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    editorialEyebrow(
                      _greeting(DateTime.now()),
                      color: pal.accent,
                      dot: true,
                    ),
                    const SizedBox(height: 16),
                    if (recent != null) ...[
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          BloomFloatBob(
                            amplitude: 2.8,
                            periodSeconds: 3.8,
                            child: PartnerAvatar(
                              _store,
                              recent,
                              size: 70,
                              stageGlow: true,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 5,
                                  ),
                                  decoration: glassCard(
                                    color: unread > 0
                                        ? pal.warmGold.withValues(alpha: 0.16)
                                        : pal.cardGlass,
                                    radius: 20,
                                    edge: unread > 0
                                        ? pal.warmGold.withValues(alpha: 0.4)
                                        : pal.hairline,
                                    shadows: pal.bubbleShadows,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      StatusPulseDot(
                                        color: unread > 0
                                            ? pal.warmGold
                                            : pal.accent,
                                        size: 6,
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        unread > 0
                                            ? '有 $unread 条未读主动消息'
                                            : recentText != null
                                            ? '最近互动伙伴'
                                            : '随时陪你聊聊',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: unread > 0
                                              ? pal.warmGold
                                              : pal.accent,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                    ],
                    Text(
                      recent == null ? '创建你的第一个伙伴' : '继续和${recent['name']}聊天',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.ink,
                        fontSize: narrow ? 29 : 38,
                        fontWeight: FontWeight.w700,
                        letterSpacing: pal.isDark ? 0.6 : -0.3,
                        shadows: pal.isDark
                            ? [
                                Shadow(color: pal.canvas, blurRadius: 18),
                                Shadow(
                                  color: pal.accentBright.withValues(
                                    alpha: 0.28,
                                  ),
                                  blurRadius: 32,
                                ),
                              ]
                            : null,
                        height: 1.32,
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (recent == null)
                      Text(
                        '取个名字，写下你希望对方有的性格和说话方式。',
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.62,
                          color: pal.muted,
                        ),
                      )
                    else
                      BloomTapScale(
                        borderRadius: 18,
                        hoverScale: 1.01,
                        pressScale: 0.99,
                        onTap: () {
                          final id = recent['id'] as int;
                          final session = recent['recent_session'] as int?;
                          if (session == null) {
                            _openPartner(id);
                          } else {
                            _switch(id, session);
                          }
                        },
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 520),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 13,
                          ),
                          decoration: glassCard(
                            color: pal.cardGlass,
                            radius: 18,
                            edge: pal.hairline,
                            shadows: pal.bubbleShadows,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Icon(
                                  _privacy
                                      ? LucideIcons.eyeOff
                                      : LucideIcons.messageCircle,
                                  size: 15,
                                  color: _privacy ? pal.muted : pal.accent,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _privacy
                                      ? '已隐藏对话预览'
                                      : recentText?.replaceAll(
                                              RegExp(r'\s+'),
                                              ' ',
                                            ) ??
                                            '从第一句问候开始。',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    height: 1.58,
                                    color: _privacy ? pal.muted : pal.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    const SizedBox(height: 26),
                    BloomTapScale(
                      borderRadius: 99,
                      hoverScale: 1.03,
                      pressScale: 0.96,
                      spotlight: false,
                      child: FilledButton.icon(
                        style: primaryPill.copyWith(
                          minimumSize: const WidgetStatePropertyAll(
                            Size(0, 48),
                          ),
                          padding: const WidgetStatePropertyAll(
                            EdgeInsets.symmetric(horizontal: 26),
                          ),
                          textStyle: const WidgetStatePropertyAll(
                            TextStyle(
                              fontFamily: 'Microsoft YaHei UI',
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        onPressed: recent == null
                            ? () => _partnerForm()
                            : () {
                                final id = recent['id'] as int;
                                final session =
                                    recent['recent_session'] as int?;
                                if (session == null) {
                                  _openPartner(id);
                                } else {
                                  _switch(id, session);
                                }
                              },
                        icon: Icon(
                          recent == null
                              ? LucideIcons.plus
                              : LucideIcons.arrowRight,
                          size: 20,
                        ),
                        label: Text(recent == null ? '创建伙伴' : '继续最近的会话'),
                      ),
                    ),
                    _guide(recent),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _openContext(Record partner) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 340,
          child: _contextPanel(partner, () => Navigator.pop(ctx)),
        ),
      ),
    );
  }

  Future<void> _permissions(int id) async {
    await showPartnerAccess(context, _store, id);
    if (mounted) setState(() {});
  }

  Future<void> _openStudio(Record partner) async {
    final ctrl = ThemeScope.maybeOf(context);
    if (ctrl == null) return;
    await showCharacterStudioDialog(
      context,
      partner: partner,
      controller: ctrl,
    );
    if (mounted) setState(() {});
  }

  Future<void> _openWallpaperFx() async {
    final ctrl = ThemeScope.maybeOf(context);
    if (ctrl == null) return;
    await showWallpaperFxDialog(context, ctrl);
    if (mounted) setState(() {});
  }

  Widget _contextPanel(Record partner, VoidCallback close) => PartnerContext(
    _store,
    partner,
    close: close,
    openMemory: () => _memory(partner),
    openAccess: () => _permissions(partner['id'] as int),
    editPartner: () => _partnerForm(partner),
    openStudio: () => _openStudio(partner),
    stageController: _sessionId != null && _store.isRpSession(_sessionId!)
        ? RpSessionStageController(
            store: _store,
            sessionId: _sessionId!,
            inspectSnapshot: _rpInspectCache[_sessionId!],
          )
        : null,
  );

  Widget _accountButton(ProfileManager accounts, {bool compact = false}) =>
      ProfileAccountPill(
        profile: accounts.activeProfile(),
        isPortableMode: accounts.isPortableMode,
        compact: compact,
        onTap: () async {
          await showAccountSwitcherDialog(
            context,
            repository: accounts,
            onOpenBackupSettings: () => _settings(5),
          );
          if (mounted) setState(() {});
        },
      );

  Widget _miniRail(Record? partner) => GlassSurface(
    radius: 20,
    blur: 24,
    color: islandGlass,
    edge: whisperRim,
    shadows: const [
      BoxShadow(color: Color(0x48010614), blurRadius: 28, offset: Offset(0, 8)),
    ],
    child: Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          const SizedBox(height: 14),
          IconButton(
            tooltip: '展开导航',
            onPressed: () => setState(() => _folded = false),
            icon: const Icon(LucideIcons.panelLeft),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ListView(
              children: [
                IconButton(
                  tooltip: '首页',
                  onPressed: () => _switch(null, null),
                  icon: const Icon(LucideIcons.house),
                ),
                IconButton(
                  tooltip: '创建伙伴',
                  onPressed: () => _partnerForm(),
                  icon: const Icon(LucideIcons.userRoundPlus),
                ),
                for (final p in _store.partners())
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: IconButton(
                      tooltip: p['name'] as String,
                      onPressed: () => _openPartner(p['id'] as int),
                      icon: PartnerAvatar(_store, p, size: 34),
                    ),
                  ),
              ],
            ),
          ),
          if (ProfileHost.of(context) case final accounts?)
            _accountButton(accounts, compact: true),
          if (ThemeScope.maybeOf(context) case final ctrl?) ...[
            BloomPaletteBar(controller: ctrl, compact: true),
            const SizedBox(height: 8),
          ],
          if (partner != null)
            IconButton(
              tooltip: '系统设置',
              onPressed: _settings,
              icon: const Icon(LucideIcons.settings),
            ),
          const SizedBox(height: 16),
        ],
      ),
    ),
  );

  Widget _sidebar(
    List<Record> partners,
    List<Record> sessions,
    Record? partner,
    bool drawer,
  ) {
    final pal = CompanionPalette.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    void choose(VoidCallback run) {
      if (drawer) _scaffold.currentState!.closeDrawer();
      run();
    }

    final filtered = partners.where(
      (p) =>
          !_finding ||
          (p['name'] as String).toLowerCase().contains(_filter.toLowerCase()),
    );
    final section = TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: 12,
      letterSpacing: .6,
      color: pal.subtle,
    );
    return GlassSurface(
      radius: drawer ? 0 : 22,
      blur: 24,
      color: drawer ? pal.islandSolid : pal.islandGlass,
      edge: pal.whisperRim,
      shadows: drawer ? null : pal.islandShadows,
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 10, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: partner == null
                                ? null
                                : () => choose(() => _switch(null, null)),
                            child: const CompanionBrand(),
                          ),
                        ),
                      ),
                    ),
                    if (!drawer)
                      IconButton(
                        tooltip: '收起导航',
                        onPressed: () => setState(() => _folded = true),
                        icon: const Icon(LucideIcons.panelLeft, size: 18),
                      ),
                    IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: pal.selectedFill,
                        foregroundColor: pal.accent,
                      ),
                      tooltip: '创建伙伴',
                      onPressed: () => choose(() => _partnerForm()),
                      icon: const Icon(LucideIcons.userRoundPlus, size: 19),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 0, 13, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: segmentTrack(
                        Row(
                          children: [
                            for (final tab in [
                              (0, '伙伴', LucideIcons.users),
                              (1, '最近', LucideIcons.history),
                              (2, '工坊', LucideIcons.sparkles),
                            ])
                              Expanded(
                                child: TextButton(
                                  onPressed: () => setState(() {
                                    _workshopMode = tab.$1 == 2;
                                    _recentOnly = tab.$1 == 1;
                                    _filter = '';
                                    _finding = false;
                                  }),
                                  style: TextButton.styleFrom(
                                    backgroundColor:
                                        (_workshopMode
                                            ? tab.$1 == 2
                                            : _recentOnly
                                            ? tab.$1 == 1
                                            : tab.$1 == 0)
                                        ? pal.selectedFill
                                        : Colors.transparent,
                                    foregroundColor:
                                        (_workshopMode
                                            ? tab.$1 == 2
                                            : _recentOnly
                                            ? tab.$1 == 1
                                            : tab.$1 == 0)
                                        ? pal.accent
                                        : pal.muted,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                    minimumSize: const Size(0, 30),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: EdgeInsets.zero,
                                  ),
                                  child: Text(
                                    tab.$2,
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      isSelected: _finding,
                      tooltip: '查找伙伴',
                      onPressed: () => setState(() {
                        _finding = !_finding;
                        _filter = '';
                        _recentOnly = false;
                      }),
                      icon: Icon(
                        _finding ? LucideIcons.x : LucideIcons.search,
                        size: 17,
                      ),
                    ),
                  ],
                ),
              ),
              if (_finding)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                  child: TextField(
                    autofocus: true,
                    onChanged: (v) => setState(() => _filter = v),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '输入伙伴名字',
                    ),
                  ),
                ),
              Expanded(
                child: _workshopMode
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: RpWorkshopView(
                          repository: RpStoreWorkshop(
                            _store,
                            defaultPartnerId: _partnerId,
                          ),
                          pickCardPath: () async {
                            final picked = await openFile(
                              acceptedTypeGroups: const [
                                XTypeGroup(
                                  label: '角色卡',
                                  extensions: ['png', 'json'],
                                ),
                              ],
                            );
                            return picked?.path;
                          },
                          onOpenSession: (sessionId) {
                            final owner = _store
                                .recentChats()
                                .where((r) => r['id'] == sessionId)
                                .firstOrNull;
                            final pid =
                                (owner?['partner_id'] as int?) ?? _partnerId;
                            setState(() {
                              _workshopMode = false;
                              _recentOnly = false;
                              _showContext = true;
                            });
                            if (pid != null) choose(() => _switch(pid, sessionId));
                          },
                        ),
                      )
                    : ListView(
                  key: ValueKey(_recentOnly),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    if (_recentOnly) ...[
                      for (final item in _store.recentChats())
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                          ),
                          leading: Icon(
                            LucideIcons.messageCircle,
                            size: 17,
                            color: pal.accent,
                          ),
                          title: Text(
                            _privacy
                                ? '会话 · ${item["id"]}'
                                : item['title'] as String? ?? '新会话',
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                          subtitle: Text(
                            '${item["name"]} · ${displayTime(item["last_activity"] as int)}',
                            style: captionStyle(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => choose(
                            () => _switch(
                              item['partner_id'] as int,
                              item['id'] as int,
                            ),
                          ),
                        ),
                    ] else ...[
                      if (filtered.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text('没有匹配的伙伴', style: captionStyle(context)),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                          child: Row(
                            children: [
                              Text('01 伙伴', style: section),
                              const Spacer(),
                              Text(
                                '${partners.length} 位',
                                style: captionStyle(context)
                                    .copyWith(fontSize: 11, color: pal.subtle),
                              ),
                            ],
                          ),
                        ),
                      for (final row in filtered)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: BloomTapScale(
                            borderRadius: 14,
                            hoverScale: 1.018,
                            pressScale: 0.96,
                            hoverLiftY: -1.5,
                            onTap: () =>
                                choose(() => _openPartner(row['id'] as int)),
                            child: AnimatedContainer(
                              duration: motionDuration(
                                context,
                                const Duration(milliseconds: 200),
                              ),
                              curve: motionCurve,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: row['id'] == _partnerId
                                    ? (pal.isDark
                                          ? pal.selectedFill
                                          : Colors.white.withValues(
                                              alpha: 0.92,
                                            ))
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: row['id'] == _partnerId
                                      ? pal.accent.withValues(
                                          alpha: pal.isDark ? 0.35 : 0.24,
                                        )
                                      : Colors.transparent,
                                ),
                                boxShadow: row['id'] == _partnerId
                                    ? [
                                        BoxShadow(
                                          color: pal.shadowColor.withValues(
                                            alpha: pal.isDark ? 0.28 : 0.06,
                                          ),
                                          blurRadius: 12,
                                          offset: const Offset(0, 3),
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Row(
                                children: [
                                  PartnerAvatar(_store, row, size: 30),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          row['name'] as String,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color: row['id'] == _partnerId
                                                ? pal.accent
                                                : pal.ink,
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          _privacy
                                              ? '已隐藏对话预览'
                                              : (row['recent_text'] as String?)
                                                        ?.replaceAll(
                                                          RegExp(r'\s+'),
                                                          ' ',
                                                        ) ??
                                                    '暂无对话',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: pal.muted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (row['id'] == _partnerId)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 4),
                                      child: StatusPulseDot(
                                        color: pal.accent,
                                        size: 5.5,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (partner != null) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(left: 10),
                              child: Text('02 近期对话', style: section),
                            ),
                            const Spacer(),
                            IconButton(
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(28),
                                padding: const EdgeInsets.all(4),
                              ),
                              tooltip: '新建会话',
                              onPressed: () => choose(
                                () => _newSession(partner['id'] as int),
                              ),
                              icon: const Icon(
                                LucideIcons.messageSquarePlus,
                                size: 15,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        for (final row in sessions)
                          _MessageChrome(
                            key: ValueKey('session-${row["id"]}'),
                            builder: (visible) {
                              final active = row['id'] == _sessionId;
                              final hasDraft =
                                  (_drafts[row['id']] ??
                                          _store.draft(row['id'] as int))
                                      .trim()
                                      .isNotEmpty &&
                                  !active;
                              final tip = hasDraft
                                  ? '有未发送的草稿'
                                  : displayTime(row['last_activity'] as int);
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Tooltip(
                                  message: tip,
                                  child: BloomTapScale(
                                    borderRadius: 11,
                                    hoverScale: 1.015,
                                    pressScale: 0.965,
                                    hoverLiftY: -1.0,
                                    onTap: () => choose(
                                      () => _switch(
                                        partner['id'] as int,
                                        row['id'] as int,
                                      ),
                                    ),
                                    child: AnimatedContainer(
                                      duration: motionDuration(
                                        context,
                                        const Duration(milliseconds: 180),
                                      ),
                                      constraints: BoxConstraints(
                                        minHeight: hasDraft ? 42 : 34,
                                      ),
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        4,
                                        4,
                                        4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: active
                                            ? (pal.isDark
                                                  ? pal.selectedFill
                                                  : Colors.white.withValues(
                                                      alpha: 0.88,
                                                    ))
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(11),
                                        border: Border.all(
                                          color: active
                                              ? pal.accent.withValues(
                                                  alpha: 0.24,
                                                )
                                              : Colors.transparent,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            hasDraft
                                                ? LucideIcons.filePenLine
                                                : LucideIcons.messageCircle,
                                            size: 13.5,
                                            color: active
                                                ? pal.accent
                                                : pal.subtle,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  _privacy
                                                      ? '会话 · ${row["id"]}'
                                                      : row['title']
                                                                as String? ??
                                                            '新会话',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: active
                                                        ? FontWeight.w600
                                                        : FontWeight.w400,
                                                    color: active
                                                        ? pal.accent
                                                        : pal.ink,
                                                  ),
                                                ),
                                                if (hasDraft)
                                                  Text(
                                                    '有未发送的草稿',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 10.5,
                                                      color: pal.warmGold,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          AnimatedOpacity(
                                            opacity: visible ? 1 : 0.14,
                                            alwaysIncludeSemantics: true,
                                            duration: const Duration(
                                              milliseconds: 140,
                                            ),
                                            child: IconButton(
                                              style: IconButton.styleFrom(
                                                minimumSize: const Size.square(
                                                  24,
                                                ),
                                                padding: EdgeInsets.zero,
                                                hoverColor: pal.danger
                                                    .withValues(alpha: .15),
                                              ),
                                              tooltip: '删除会话',
                                              onPressed: () => choose(
                                                () => _deleteSession(
                                                  partner['id'] as int,
                                                  row['id'] as int,
                                                ),
                                              ),
                                              icon: const Icon(
                                                LucideIcons.trash2,
                                                size: 13.5,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ],
                  ],
                ),
              ),
              if (ProfileHost.of(context) case final accounts?)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: _accountButton(accounts),
                ),
              if (themeCtrl != null &&
                  (partner == null ||
                      MediaQuery.sizeOf(context).width -
                              (_folded ? 82 : 272) -
                              ((_showContext ?? false) ? 264 : 0) <
                          920)) ...[
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    4,
                    12,
                    partner == null ? 10 : 4,
                  ),
                  child: BloomPaletteBar(controller: themeCtrl),
                ),
              ],
              if (partner == null && themeCtrl != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: _SidebarQuickChip(
                          icon: LucideIcons.sparkles,
                          label: '画布特效',
                          active: themeCtrl.enabledFx.isNotEmpty,
                          onTap: () => choose(_openWallpaperFx),
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SidebarQuickChip(
                        icon: _privacy ? LucideIcons.eyeOff : LucideIcons.eye,
                        label: _privacy ? '隐身' : '隐私',
                        active: _privacy,
                        onTap: () => choose(
                          () => _preference('privacy_mode', !_privacy),
                        ),
                      ),
                    ],
                  ),
                ),
              if (partner != null) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                  child: Builder(
                    builder: (_) {
                      final pid = partner['id'] as int;
                      final modeTitle = _store.tools.enabled
                          ? _store.tools.mode(pid).title
                          : '总开关已关闭';
                      return BloomTapScale(
                        borderRadius: 14,
                        hoverScale: 1.015,
                        hoverLiftY: -1,
                        onTap: () => choose(() => _permissions(pid)),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 9,
                          ),
                          decoration: glassCard(
                            color: pal.pillBg,
                            radius: 14,
                            edge: pal.accent.withValues(alpha: 0.24),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.shieldCheck,
                                size: 15,
                                color: pal.accent,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '伙伴权限 · $modeTitle',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: pal.ink,
                                      ),
                                    ),
                                    Text(
                                      _store.tools.enabled
                                          ? '点击管理目录、应用与授权'
                                          : '总开关已关闭 · 点此管理',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: pal.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '管理 ›',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: pal.accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: _SidebarQuickChip(
                          icon: LucideIcons.sparkles,
                          label: '展示室',
                          active: themeCtrl?.showDeskPet ?? true,
                          onTap: () => choose(() => _openStudio(partner)),
                        ),
                      ),
                      const SizedBox(width: 5),
                      _SidebarQuickChip(
                        icon: _privacy ? LucideIcons.eyeOff : LucideIcons.eye,
                        label: _privacy ? '隐身' : '隐私',
                        active: _privacy,
                        onTap: () => choose(
                          () => _preference('privacy_mode', !_privacy),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: BloomTapScale(
                          borderRadius: 10,
                          hoverScale: 1.02,
                          pressScale: 0.96,
                          onTap: () => choose(_settings),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: pal.cardGlass,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: _store.unread > 0
                                    ? pal.warmGold.withValues(alpha: 0.45)
                                    : pal.hairline,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_store.unread > 0)
                                  StatusPulseDot(color: pal.warmGold, size: 5.5)
                                else
                                  Icon(
                                    LucideIcons.settings,
                                    size: 12.5,
                                    color: pal.muted,
                                  ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    '系统设置',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: _store.unread > 0
                                          ? pal.warmGold
                                          : pal.ink,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    Record? partner,
    bool narrow,
    double width,
    bool contextOpen,
    bool canDock,
  ) {
    final pal = CompanionPalette.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    final id = partner?['id'] as int?;
    final modelId = partner?['model_id'] as int?;
    final model = modelId == null ? null : _store.model(modelId);
    final pending = id == null ? 0 : _store.pendingMemoryCount(id);
    final streaming =
        _live[_sessionId] != null || _preparing.containsKey(_sessionId);
    return SizedBox(
      height: 62,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            narrow ? 10 : 18,
            10,
            narrow ? 10 : 18,
            4,
          ),
          child: Row(
            children: [
              if (narrow) ...[
                GlassSurface(
                  radius: 999,
                  blur: 20,
                  color: pal.islandGlass,
                  edge: pal.hairlineStrong,
                  shadows: pal.bubbleShadows,
                  child: IconButton(
                    tooltip: '伙伴和会话',
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(36),
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: () => _scaffold.currentState!.openDrawer(),
                    icon: const Icon(LucideIcons.menu, size: 17),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (partner != null) ...[
                // Left floating identity stadium pill
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: GlassSurface(
                      radius: 999,
                      blur: 22,
                      color: pal.islandGlass,
                      edge: pal.hairlineStrong,
                      shadows: pal.bubbleShadows,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (width >= 760)
                            BloomTapScale(
                              borderRadius: 99,
                              hoverScale: 1.03,
                              hoverLiftY: -1,
                              spotlight: false,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: pal.muted,
                                  minimumSize: const Size(0, 30),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () => _switch(null, null),
                                icon: const Icon(
                                  LucideIcons.chevronLeft,
                                  size: 14,
                                ),
                                label: const Text(
                                  '返回首页',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            )
                          else
                            IconButton(
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(28),
                                padding: const EdgeInsets.all(4),
                              ),
                              tooltip: '返回首页',
                              onPressed: () => _switch(null, null),
                              icon: const Icon(
                                LucideIcons.chevronLeft,
                                size: 15,
                              ),
                            ),
                          if (width >= 620) ...[
                            Container(
                              width: 1,
                              height: 20,
                              color: pal.hairline,
                              margin: const EdgeInsets.only(right: 8),
                            ),
                            Tooltip(
                              message: '打开角色展示室 · 60fps 小人',
                              child: BloomTapScale(
                                borderRadius: 99,
                                hoverScale: 1.08,
                                onTap: () => _openStudio(partner),
                                child: BloomFloatBob(
                                  amplitude: 1.2,
                                  periodSeconds: 3.6,
                                  child: PartnerAvatar(
                                    _store,
                                    partner,
                                    size: 32,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                          ],
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Tooltip(
                                  message: '打开角色展示室 · 60fps 小人',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: () => _openStudio(partner),
                                    child: Text(
                                      partner['name'] as String,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        height: 1.15,
                                        fontWeight: FontWeight.w600,
                                        color: pal.ink,
                                      ),
                                    ),
                                  ),
                                ),
                                Tooltip(
                                  message: '选择伙伴模型',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: () => _models(partner),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 220,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              model == null
                                                  ? (modelId == null
                                                        ? '选择模型'
                                                        : '模型不可用')
                                                  : "${model['name']} · ${model['model']}",
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10.8,
                                                height: 1.15,
                                                color: pal.muted,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Icon(
                                            LucideIcons.chevronDown,
                                            color: pal.subtle,
                                            size: 11,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (streaming || width >= 980) ...[
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: glassCard(
                                color: pal.pillBg,
                                radius: 999,
                                edge: pal.accent.withValues(alpha: 0.28),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (streaming) ...[
                                    StatusPulseDot(color: pal.accent, size: 5),
                                    const SizedBox(width: 5),
                                  ],
                                  Text(
                                    streaming
                                        ? (_live[_sessionId]?.regenerating ==
                                                  true
                                              ? '重新生成中'
                                              : '思考中')
                                        : '静谧陪伴',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: pal.accent,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (pending > 0) ...[
                  Tooltip(
                    message: '$pending 条记忆待确认',
                    child: TextButton(
                      onPressed: () => _memory(partner, pending: true),
                      style: microPillStyle(color: pal.warmGold),
                      child: Text('$pending 条待确认'),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                // Right floating control dock stadium pill
                GlassSurface(
                  radius: 999,
                  blur: 22,
                  color: pal.islandGlass,
                  edge: pal.hairlineStrong,
                  shadows: pal.bubbleShadows,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      BloomTapScale(
                        borderRadius: 99,
                        hoverScale: 1.05,
                        pressScale: 0.94,
                        hoverLiftY: -1.5,
                        spotlight: false,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: pal.ink,
                            iconColor: pal.accent,
                            backgroundColor: pal.pillBg,
                            shape: const StadiumBorder(),
                            minimumSize: const Size(0, 30),
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _memory(partner),
                          icon: const Icon(LucideIcons.orbit, size: 14),
                          label: const Text(
                            '记忆',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (themeCtrl != null && width >= 920) ...[
                        Container(
                          width: 1,
                          height: 18,
                          color: pal.hairline,
                          margin: const EdgeInsets.symmetric(horizontal: 7),
                        ),
                        SizedBox(
                          width: 212,
                          child: BloomPaletteBar(controller: themeCtrl),
                        ),
                        Container(
                          width: 1,
                          height: 18,
                          color: pal.hairline,
                          margin: const EdgeInsets.only(left: 7, right: 3),
                        ),
                      ],
                      BloomTapScale(
                        borderRadius: 99,
                        hoverScale: 1.12,
                        pressScale: 0.9,
                        hoverLiftY: -1.5,
                        spotlight: false,
                        child: IconButton(
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(30),
                            padding: const EdgeInsets.all(4),
                            shape: const CircleBorder(),
                          ),
                          tooltip: '搜索聊天',
                          onPressed: () => _search(id!),
                          icon: const Icon(LucideIcons.search, size: 15),
                        ),
                      ),
                      if (width > 640)
                        BloomTapScale(
                          borderRadius: 99,
                          hoverScale: 1.12,
                          pressScale: 0.9,
                          hoverLiftY: -1.5,
                          spotlight: false,
                          child: IconButton(
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(30),
                              padding: const EdgeInsets.all(4),
                              shape: const CircleBorder(),
                            ),
                            tooltip: '壁纸与氛围特效',
                            onPressed: _openWallpaperFx,
                            icon: const Icon(LucideIcons.image, size: 15),
                          ),
                        ),
                      if (width > 640)
                        BloomTapScale(
                          borderRadius: 99,
                          hoverScale: 1.12,
                          pressScale: 0.9,
                          hoverLiftY: -1.5,
                          spotlight: false,
                          child: IconButton(
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(30),
                              padding: const EdgeInsets.all(4),
                              shape: const CircleBorder(),
                            ),
                            tooltip: '伙伴权限',
                            onPressed: () => _permissions(id!),
                            icon: const Icon(LucideIcons.shieldCheck, size: 15),
                          ),
                        ),
                      if (width > 550)
                        BloomTapScale(
                          borderRadius: 99,
                          hoverScale: 1.12,
                          pressScale: 0.9,
                          hoverLiftY: -1.5,
                          spotlight: false,
                          child: IconButton(
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(30),
                              padding: const EdgeInsets.all(4),
                              shape: const CircleBorder(),
                            ),
                            isSelected: contextOpen,
                            tooltip: contextOpen ? '隐藏伙伴档案' : '查看伙伴档案',
                            icon: Icon(
                              LucideIcons.panelRight,
                              size: 15,
                              color: contextOpen ? pal.accent : pal.muted,
                            ),
                            onPressed: () => canDock
                                ? setState(() => _showContext = !contextOpen)
                                : _openContext(partner),
                          ),
                        ),
                      PopupMenuButton<String>(
                        tooltip: '伙伴操作',
                        padding: const EdgeInsets.all(4),
                        icon: const Icon(
                          LucideIcons.ellipsisVertical,
                          size: 15,
                        ),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'new', child: Text('新建会话')),
                          PopupMenuItem(value: 'edit', child: Text('编辑人设')),
                          PopupMenuItem(value: 'context', child: Text('伙伴档案')),
                          PopupMenuItem(value: 'access', child: Text('能力权限')),
                          PopupMenuItem(value: 'delete', child: Text('删除伙伴')),
                        ],
                        onSelected: (value) {
                          switch (value) {
                            case 'new':
                              _newSession(id!);
                            case 'context':
                              _openContext(partner);
                            case 'access':
                              unawaited(_permissions(id!));
                            case 'edit':
                              unawaited(_partnerForm(partner));
                            case 'delete':
                              unawaited(_deletePartner(partner));
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ] else
                Expanded(
                  child: Text(
                    '聊天',
                    style: TextStyle(
                      color: pal.ink,
                      fontWeight: FontWeight.w600,
                      fontSize: 22,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty(
    IconData icon,
    String title,
    String? detail, {
    String? button,
    VoidCallback? action,
    IconData buttonIcon = LucideIcons.plus,
  }) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 98,
            height: 98,
            margin: const EdgeInsets.only(bottom: 23),
            decoration: BoxDecoration(
              color: leaf,
              border: Border.all(color: border),
              borderRadius: BorderRadius.circular(30),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x22a9bcff),
                  blurRadius: 22,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Icon(icon, size: 36, color: accent),
          ),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: ink,
            ),
          ),
          if (detail != null) ...[
            const SizedBox(height: 9),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: muted, height: 1.5),
            ),
          ],
          if (button != null) ...[
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: action,
              icon: Icon(buttonIcon, size: 19),
              label: Text(button),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _conversation(Record partner) {
    final session = _sessionId;
    final id = partner['id'] as int;
    if (session == null) {
      return _empty(
        LucideIcons.messageCircle,
        '还没有会话',
        '为这个伙伴开启一段新对话。',
        button: '新建会话',
        action: () => _newSession(id),
      );
    }
    final anchor = _messageAnchor;
    final rows = _store.messages(
      id,
      session,
      limit: _messageLimit + 1,
      before: anchor,
    );
    final hasOlder = rows.length > _messageLimit;
    final visible = hasOlder ? rows.skip(1).toList() : rows;
    final later = anchor == null
        ? const <Record>[]
        : _store.messages(id, session, from: anchor, limit: _laterLimit + 1);
    final hasLater = later.length > _laterLimit;
    final live = _live[session];
    final preparing = _preparing.containsKey(session);
    final last = (later.isEmpty ? visible : later).lastOrNull;
    final candidate =
        last != null && last['latest'] == 1 && last['selected_version'] != null
        ? (last['operation_id'] as int?)
        : null;
    final editable =
        candidate != null &&
            live == null &&
            !preparing &&
            _store.canEditTurn(id, session, candidate)
        ? candidate
        : null;
    final seen = _seenMessages[session];
    final initialLoad = seen == null;
    final tracker = _seenMessages.putIfAbsent(session, () => <int>{});
    if (initialLoad) {
      for (final m in visible) {
        tracker.add(m['id'] as int);
      }
      for (final m in later) {
        tracker.add(m['id'] as int);
      }
    }
    Widget messageRow(Record message) {
      final msgId = message['id'] as int;
      final animate = !initialLoad && tracker.add(msgId);
      final text = live?.regenerating != true && live?.turn.assistantId == msgId
          ? (live!.brief ? '' : live.text.toString())
          : message['body'] as String;
      return Center(
        key: ValueKey(msgId),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: chatWidth),
          child: FadeSlideIn(
            animate: animate,
            child: _bubble(
              partner,
              message,
              text,
              canRetry: live == null && !preparing,
              canEdit: editable == msgId,
              session: session,
            ),
          ),
        ),
      );
    }

    Widget olderButton() => Center(
      child: TextButton(
        onPressed: () => setState(() => _messageLimit += 60),
        child: const Text('加载更早的消息'),
      ),
    );

    final pal = CompanionPalette.of(context);
    final themeCtrl = ThemeScope.maybeOf(context);
    final viewport = MediaQuery.sizeOf(context);
    final showFloatingPet =
        themeCtrl != null &&
        themeCtrl.showDeskPet &&
        viewport.width >= 860 &&
        viewport.height >= 600;

    return Stack(
      children: [
        Column(
          children: [
            if (anchor == null && visible.isEmpty)
              _guide(partner, inChat: true),
            if (partner['model_id'] == null ||
                _store.model(partner['model_id'] as int) == null ||
                anchor != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                child: Center(
                  child: GlassSurface(
                    radius: 999,
                    blur: 18,
                    color: pal.islandGlass,
                    edge: pal.hairlineStrong,
                    shadows: pal.bubbleShadows,
                    padding: const EdgeInsets.fromLTRB(14, 5, 8, 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          anchor == null
                              ? LucideIcons.info
                              : LucideIcons.bookmark,
                          color: pal.accent,
                          size: 15,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            anchor == null
                                ? (partner['model_id'] == null
                                      ? '请选择已接入的模型'
                                      : '当前模型不可用，请重新选择')
                                : _anchorFromMemory
                                ? '正在查看记忆来源'
                                : _anchorFromContact
                                ? '正在查看主动消息'
                                : '正在查看搜索结果',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, color: pal.ink),
                          ),
                        ),
                        if (anchor == null) ...[
                          const SizedBox(width: 6),
                          TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              backgroundColor: pal.pillBg,
                              foregroundColor: pal.accent,
                              shape: const StadiumBorder(),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => _models(partner),
                            child: const Text(
                              '选择聊天模型',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(
              child: visible.isEmpty && later.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: GlassSurface(
                          radius: 24,
                          blur: 22,
                          color: pal.islandGlass,
                          edge: pal.hairlineStrong,
                          shadows: pal.bubbleShadows,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 28,
                            vertical: 20,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              BloomFloatBob(
                                amplitude: 2.2,
                                periodSeconds: 3.8,
                                child: PartnerAvatar(
                                  _store,
                                  partner,
                                  size: 52,
                                  stageGlow: true,
                                ),
                              ),
                              const SizedBox(width: 16),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      partner['name'] as String,
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: pal.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '和${partner['name']}开启一段新对话',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: pal.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : Stack(
                      children: [
                        ShaderMask(
                          blendMode: BlendMode.dstIn,
                          shaderCallback: (bounds) => const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              Colors.white,
                              Colors.white,
                            ],
                            stops: [0.0, 0.055, 1.0],
                          ).createShader(bounds),
                          child: anchor == null
                              ? ListView.builder(
                                  key: ValueKey(session),
                                  controller: _scroll,
                                  padding: const EdgeInsets.fromLTRB(
                                    18,
                                    28,
                                    18,
                                    18,
                                  ),
                                  itemCount:
                                      visible.length + (hasOlder ? 1 : 0),
                                  itemBuilder: (_, index) =>
                                      hasOlder && index == 0
                                      ? olderButton()
                                      : messageRow(
                                          visible[index - (hasOlder ? 1 : 0)],
                                        ),
                                )
                              : CustomScrollView(
                                  key: ValueKey((session, anchor)),
                                  controller: _scroll,
                                  center: const ValueKey('message-anchor'),
                                  slivers: [
                                    SliverPadding(
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        28,
                                        18,
                                        0,
                                      ),
                                      sliver: SliverList.builder(
                                        itemCount:
                                            visible.length + (hasOlder ? 1 : 0),
                                        itemBuilder: (_, index) =>
                                            index == visible.length
                                            ? olderButton()
                                            : messageRow(
                                                visible[visible.length -
                                                    1 -
                                                    index],
                                              ),
                                      ),
                                    ),
                                    SliverPadding(
                                      key: const ValueKey('message-anchor'),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 20,
                                        horizontal: 18,
                                      ),
                                      sliver: SliverList.builder(
                                        itemCount: later.length,
                                        itemBuilder: (_, index) =>
                                            hasLater && index == _laterLimit
                                            ? Center(
                                                child: TextButton(
                                                  onPressed: () => setState(
                                                    () => _laterLimit += 60,
                                                  ),
                                                  child: const Text('加载之后的消息'),
                                                ),
                                              )
                                            : messageRow(later[index]),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        if (_awayFromLatest || anchor != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 10,
                            child: Center(
                              child: FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(
                                  shape: const StadiumBorder(),
                                  backgroundColor: surface,
                                  foregroundColor: accent,
                                  side: const BorderSide(color: hairlineStrong),
                                ),
                                onPressed: _positionMessages,
                                icon: const Icon(
                                  LucideIcons.arrowDown,
                                  size: 16,
                                ),
                                label: const Text('回到最新'),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
            Composer(
              key: ValueKey('composer-$session'),
              quote: _store.draftQuote(session),
              partnerName: partner['name'] as String,
              onTapQuote: () {
                final q = _store.draftQuote(session);
                if (q != null) _positionMessages(message: q['id'] as int);
              },
              onClearQuote: () => setState(() => _store.quote(session, null)),
              activeFolder: _folder?.active(_store.tools, id, session) == true
                  ? _folder!.root
                  : null,
              forgetFolder: () {
                _forgetFolder?.cancel();
                _folder?.closed = true;
                if (_live[session]?.automatic?.used == true) {
                  _finish(_live[session]!, 'cancelled', '已结束目录访问。');
                }
                setState(() => _folder = null);
              },
              input: _input,
              focus: _composeFocus,
              changed: (value) => _saveDraft(session, value),
              send: _sendNow,
              enqueue: _enqueue,
              openQueue: () => _openQueue(id, session),
              cancel: () {
                if (live != null) _finish(live, 'cancelled', '已取消，可重试。');
              },
              pending: _store.waiting(session).length,
              paused: _store.paused(session),
              preparing: preparing,
              online: live != null,
              tools: () => _permissions(id),
              device: (c) => _useDevice(c, id, session),
              local: () async {
                if (live != null || preparing || _input.text.trim().isEmpty) {
                  _notice('请先写好问题，并等当前回复结束。');
                  return;
                }
                final task = await chooseTask(context, _store, id);
                if (mounted && task != null && _sessionId == session) {
                  await _send(null, null, null, task);
                }
              },
              files: _files[session] ?? const [],
              addFiles: () => _pickFiles(session),
              removeFile: (file) =>
                  setState(() => _files[session]?.remove(file)),
            ),
          ],
        ),
        if (showFloatingPet)
          FloatingCompanionPet(
            key: ValueKey('pet-$id'),
            partner: partner,
            controller: themeCtrl,
            latestMessage: last?['body'] as String?,
            onContinueInChat: (text) {
              _input.text = text;
              _input.selection = TextSelection.collapsed(offset: text.length);
              _saveDraft(session, text);
              _focusComposer();
            },
            onOpenStudio: () => _openStudio(partner),
          ),
      ],
    );
  }

  void _quote(int session, int id, [String? excerpt]) {
    if (_sessionId != session) return;
    try {
      _store.quote(session, id, excerpt);
      setState(() {});
      _focusComposer();
    } on StateError {
      _notice('原消息已变化，请重新引用。');
    }
  }

  Widget _versions(int partner, int session, Record row, bool idle) {
    final id = row['id'] as int;
    final version = row['selected_version'] as int;
    final count = row['versions'] as int;
    final enabled =
        idle && (_store.waiting(session).isEmpty || _store.paused(session));
    void choose(int target) {
      try {
        final turn = _store.revisionTurn(partner, session, id);
        _store.revise(partner, turn, version: target);
        _sentMemories[session]?.remove(id);
        setState(() {});
      } on StateError {
        _notice('会话已变化，请重新选择。');
      }
    }

    final pal = CompanionPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          if (count > 1)
            Container(
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: glassCard(
                color: pal.hoverFill,
                radius: 20,
                edge: pal.hairlineStrong,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: 22,
                    child: IconButton(
                      tooltip: '上一版',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 22,
                        height: 22,
                      ),
                      icon: const Icon(LucideIcons.chevronLeft, size: 14),
                      onPressed: enabled && version > 1
                          ? () => choose(version - 1)
                          : null,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Text(
                      '$version / $count',
                      style: captionStyle(context).copyWith(
                        color: pal.ink,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 22,
                    child: IconButton(
                      tooltip: '下一版',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 22,
                        height: 22,
                      ),
                      icon: const Icon(LucideIcons.chevronRight, size: 14),
                      onPressed: enabled && version < count
                          ? () => choose(version + 1)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          if (count < 5)
            TextButton.icon(
              style: microPillStyle(color: pal.accent),
              icon: const Icon(LucideIcons.refreshCw, size: 13),
              label: const Text('重新生成'),
              onPressed: enabled
                  ? () => _send(row, null, null, null, null, true)
                  : null,
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: glassCard(
                color: pal.hoverFill,
                radius: 14,
                edge: pal.hairline,
              ),
              child: Text('已达 5 个版本上限', style: captionStyle(context)),
            ),
        ],
      ),
    );
  }

  Future<void> _reviewTurn(Record partner, int operation) async {
    final owner = partner['id'] as int;
    final openAll = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, refresh) {
          final items = _store.turnMemories(owner, operation);
          final added = items.where((m) => m['action'] == 'inserted').toList();
          Future<void> undo(List<Record> rows) async {
            if (!await confirmAction(
                  dialog,
                  '撤销 ${rows.length} 条新增记忆？',
                  '${rows.map((r) => '• ${r["body"]}').join('\n')}\n\n已提升的共享副本将独立保留。',
                  action: '确认撤销',
                ) ||
                !dialog.mounted) {
              return;
            }
            try {
              _store.undoMemories(
                owner,
                operation,
                rows.map((r) => r['id'] as int).toSet(),
              );
            } on StateError {
              _notice('记忆已变化，请重新核对。');
            }
            if (dialog.mounted) refresh(() {});
            if (mounted) setState(() {});
          }

          return FormDialog(
            eyebrow: '本轮记忆核对',
            title: '本轮记忆',
            titleIcon: LucideIcons.bookmarkCheck,
            width: 540,
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (items.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 20,
                    ),
                    decoration: glassCard(radius: 14),
                    child: const Text(
                      '本轮没有保留的记忆。',
                      style: caption,
                      textAlign: TextAlign.center,
                    ),
                  ),
                for (final m in items) ...[
                  Builder(
                    builder: (_) {
                      final isNew = m['action'] == 'inserted';
                      final temp = m['temporal'] == 'temporary';
                      final until = m['valid_until'] as int?;
                      final color =
                          orbitColors[memoryTypes
                              .indexOf(m['type'] as String? ?? '')
                              .clamp(0, 4)];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
                        decoration: glassCard(
                          color: isNew ? const Color(0xAB091830) : cardGlass,
                          radius: 14,
                          edge: isNew ? hairlineStrong : hairline,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 7,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                starDot(color, size: 6.5),
                                Text(
                                  "${m['type']}${m['label'] == '' ? '' : " · ${m['label']}"}",
                                  style: TextStyle(
                                    color: Color.lerp(color, ink, .28),
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isNew
                                        ? accent.withValues(alpha: .14)
                                        : const Color(0x16FFFFFF),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    isNew ? '本轮新增' : '已有记忆',
                                    style: TextStyle(
                                      color: isNew ? accent : muted,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (temp)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: warmGold.withValues(alpha: .14),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      until == null
                                          ? '限时状态'
                                          : '限时 · 至 ${DateTime.fromMillisecondsSinceEpoch(until).toIso8601String().substring(0, 10)}',
                                      style: const TextStyle(
                                        color: warmGold,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                if (m['shared_id'] != null)
                                  Text(
                                    '已有独立共享副本',
                                    style: caption.copyWith(color: lavender),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(m['body'] as String, style: bodyText),
                            if ((m['evidence'] as String? ?? '').isNotEmpty)
                              Container(
                                margin: const EdgeInsets.only(top: 8),
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  6,
                                  10,
                                  6,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0x45040B18),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border(
                                    left: BorderSide(
                                      color: color.withValues(alpha: .65),
                                      width: 2,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  '依据 · ${m["evidence"]}',
                                  style: caption,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                TextButton.icon(
                                  style: microPillStyle(),
                                  onPressed: () async {
                                    await showDialog<bool>(
                                      context: dialog,
                                      builder: (_) =>
                                          MemoryForm(_store, owner, memory: m),
                                    );
                                    if (dialog.mounted) refresh(() {});
                                    if (mounted) setState(() {});
                                  },
                                  icon: const Icon(
                                    LucideIcons.pencil,
                                    size: 13,
                                  ),
                                  label: const Text('修正'),
                                ),
                                if (isNew)
                                  TextButton.icon(
                                    style: microPillStyle(color: danger),
                                    onPressed: () => undo([m]),
                                    icon: const Icon(
                                      LucideIcons.undo2,
                                      size: 13,
                                    ),
                                    label: const Text('撤销此条'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
            actions: [
              if (added.isNotEmpty)
                OutlinedButton(
                  style: dangerStyle,
                  onPressed: () => undo(added),
                  child: const Text('撤销本轮新增'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('打开全部记忆'),
              ),
              FilledButton(
                style: primaryPill,
                onPressed: () => Navigator.pop(dialog),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && openAll == true) await _memory(partner);
  }

  Widget _bubble(
    Record partner,
    Record row,
    String text, {
    required bool canRetry,
    required bool canEdit,
    required int session,
  }) {
    final id = row['id'] as int;
    final isUser = row['role'] == 'user';
    final state = row['state'] as String;
    final errored = state != 'streaming' && state != 'complete';
    final strayCode =
        !isUser && isStrayCodeReply(row['turn_input'] as String? ?? '', text);
    final expanded = _expandedReplies.contains(id);
    final highlighted = id == _messageAnchor;
    final sent = _sentMemories[session]?[id];
    final hasActions = (text.isNotEmpty || canRetry) && state != 'streaming';
    final canRegenerate =
        row['operation_id'] != null &&
        row['selected_version'] != null &&
        row['latest'] == 1 &&
        (row['versions'] as int? ?? 1) < 5 &&
        canRetry &&
        (_store.waiting(session).isEmpty || _store.paused(session));
    void copyMessage() =>
        Clipboard.setData(ClipboardData(text: text))
            .then((_) => _notice('已复制消息。'));
    List<PopupMenuEntry<String>> moreItems() => [
      if (state == 'complete' &&
          text.trim().isNotEmpty &&
          (!strayCode || expanded))
        const PopupMenuItem(value: 'memory', child: Text('保存为记忆')),
      if (canRegenerate)
        const PopupMenuItem(value: 'regen', child: Text('重新生成')),
      if (canEdit) const PopupMenuItem(value: 'edit', child: Text('编辑消息')),
      if (canRetry && state != 'streaming')
        const PopupMenuItem(value: 'delete', child: Text('删除消息')),
    ];

    void selectAction(String choice) {
      if (!mounted || _sessionId != session) return;
      switch (choice) {
        case 'copy':
          copyMessage();
        case 'quote':
          _quote(session, id);
        case 'memory':
          unawaited(_saveMessage(partner, session, id));
        case 'regen':
          unawaited(_send(row, null, null, null, null, true));
        case 'edit':
        case 'delete':
          unawaited(
            _changeMessage(
              partner['id'] as int,
              session,
              row,
              edit: choice == 'edit',
            ),
          );
      }
    }

    Future<void> openBubbleMenu(Offset globalPosition) async {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox;
      final choice = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          globalPosition & const Size(1, 1),
          Offset.zero & overlay.size,
        ),
        items: [
          if (text.isNotEmpty)
            const PopupMenuItem(value: 'copy', child: Text('复制消息')),
          if (state == 'complete' && text.isNotEmpty)
            const PopupMenuItem(value: 'quote', child: Text('引用回复')),
          ...moreItems(),
        ],
      );
      if (choice != null) selectAction(choice);
    }

    final pal = CompanionPalette.of(context);
    return _MessageChrome(
      key: ValueKey(id),
      builder: (showActions) {
        final ghost = IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(28),
          fixedSize: const Size.square(28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const CircleBorder(),
        );
        final actions = AnimatedOpacity(
          opacity: showActions ? 1 : 0,
          alwaysIncludeSemantics: true,
          duration: motionDuration(context, const Duration(milliseconds: 130)),
          curve: motionCurve,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
            decoration: glassCard(
              radius: 20,
              color: pal.menuSurface,
              edge: pal.whisperRim,
              shadows: pal.bubbleShadows,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (text.isNotEmpty)
                  IconButton(
                    style: ghost,
                    tooltip: '复制消息',
                    icon: const Icon(LucideIcons.copy, size: 14),
                    onPressed: copyMessage,
                  ),
                if (state == 'complete' && text.isNotEmpty)
                  IconButton(
                    style: ghost,
                    tooltip: '引用回复',
                    onPressed: () => _quote(session, id),
                    icon: const Icon(LucideIcons.quote, size: 14),
                  ),
                if (isUser || state == 'complete' || canRetry)
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
                    padding: EdgeInsets.zero,
                    iconSize: 15,
                    constraints: const BoxConstraints(minWidth: 124),
                    icon: SizedBox.square(
                      dimension: 28,
                      child: Icon(
                        LucideIcons.ellipsis,
                        size: 15,
                        color: pal.muted,
                      ),
                    ),
                    onSelected: selectAction,
                    itemBuilder: (_) => moreItems(),
                  ),
              ],
            ),
          ),
        );
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Align(
            alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 684),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isUser && hasActions) actions,
                  if (!isUser) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: PartnerAvatar(_store, partner, size: 28),
                    ),
                    const SizedBox(width: 9),
                  ],
                  Flexible(
                    child: GestureDetector(
                      onSecondaryTapDown: hasActions
                          ? (d) => openBubbleMenu(d.globalPosition)
                          : null,
                      child: AnimatedContainer(
                        duration: motionDuration(
                          context,
                          const Duration(milliseconds: 220),
                        ),
                        curve: motionCurve,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: isUser
                              ? null
                              : pal.bubblePartner.withValues(
                                  alpha: _appearance.bubbleOpacityPercent / 100,
                                ),
                          boxShadow: [
                            ...pal.bubbleShadows,
                            if (highlighted)
                              BoxShadow(
                                color: pal.lavender.withValues(alpha: .36),
                                blurRadius: 20,
                              ),
                          ],
                          gradient: !isUser
                              ? null
                              : LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    pal.bubbleUserStart,
                                    pal.bubbleUserEnd,
                                  ],
                                ),
                          border: Border.all(
                            color: highlighted
                                ? pal.lavender
                                : isUser
                                ? Colors.white.withValues(
                                    alpha: pal.isDark ? 0.18 : 0.22,
                                  )
                                : pal.bubblePartnerEdge,
                            width: highlighted ? 1.8 : 1,
                          ),
                          borderRadius: BorderRadius.only(
                            topLeft: Radius.circular(isUser ? 22 : 6),
                            topRight: Radius.circular(isUser ? 6 : 22),
                            bottomLeft: const Radius.circular(22),
                            bottomRight: const Radius.circular(22),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (row['has_quote'] != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: row['quote_id'] == null
                                        ? null
                                        : () => _positionMessages(
                                            message: row['quote_id'] as int,
                                          ),
                                    child: Container(
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        6,
                                        10,
                                        6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isUser
                                            ? const Color(0x26FFFFFF)
                                            : pal.hoverFill,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border(
                                          left: BorderSide(
                                            color: row['quote_id'] == null
                                                ? pal.subtle
                                                : isUser
                                                ? const Color(0xAAF8FCFF)
                                                : pal.accent.withValues(
                                                    alpha: 0.72,
                                                  ),
                                            width: 2.2,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              row['quote_excerpt'] as String? ??
                                                  '原消息已删除',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: captionStyle(context)
                                                  .copyWith(
                                                    color:
                                                        row['quote_id'] == null
                                                        ? (isUser
                                                              ? const Color(
                                                                  0xAAFFFFFF,
                                                                )
                                                              : pal.subtle)
                                                        : isUser
                                                        ? const Color(
                                                            0xE6FFFFFF,
                                                          )
                                                        : pal.muted,
                                                    fontStyle:
                                                        row['quote_id'] == null
                                                        ? FontStyle.italic
                                                        : FontStyle.normal,
                                                    height: 1.45,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (!isUser &&
                                state == 'streaming' &&
                                _live[session]?.progress != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  _live[session]!.progress!,
                                  style: captionStyle(context),
                                ),
                              )
                            else if (row['tool_source']
                                case final String source)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: SelectableText(
                                  source,
                                  style: captionStyle(context),
                                ),
                              ),
                            if (text.isNotEmpty && (!strayCode || expanded))
                              messageContent(
                                text,
                                textColor: isUser ? pal.bubbleUserInk : null,
                                roleplayItalic: _appearance.roleplayItalic,
                                fontScale: _appearance.fontScalePercent / 100,
                                onQuote: state == 'complete'
                                    ? (value) => _quote(session, id, value)
                                    : null,
                              ),
                            if (isUser && row['edited_at'] != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  '已编辑',
                                  style: captionStyle(context).copyWith(
                                    color: pal.bubbleUserInk.withValues(
                                      alpha: .72,
                                    ),
                                  ),
                                ),
                              ),
                            if (row['operation_id'] != null &&
                                row['selected_version'] != null &&
                                row['latest'] == 1)
                              _versions(
                                partner['id'] as int,
                                session,
                                row,
                                canRetry,
                              ),
                            if (!isUser &&
                                _live[session]?.regenerating == true &&
                                _live[session]?.turn.assistantId == id)
                              const Padding(
                                padding: EdgeInsets.only(top: 6),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    StatusPulseDot(color: accent, size: 6),
                                    SizedBox(width: 7),
                                    Text('正在重新生成…', style: caption),
                                  ],
                                ),
                              ),
                            if (!isUser &&
                                state == 'complete' &&
                                (row['saved_count'] as int? ?? 0) > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: TextButton.icon(
                                  style: microPillStyle(color: pal.accent),
                                  onPressed: () => _reviewTurn(
                                    partner,
                                    row['operation_id'] as int,
                                  ),
                                  icon: const Icon(
                                    LucideIcons.bookmarkCheck,
                                    size: 14,
                                  ),
                                  label: Text(
                                    '已记住 ${row["saved_count"]} 条',
                                    style: captionStyle(
                                      context,
                                      color: pal.accent,
                                    ),
                                  ),
                                ),
                              ),
                            if (row['contact_rule'] case final int ruleId)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    TextButton.icon(
                                      style: microPillStyle(
                                        color: pal.warmGold,
                                      ),
                                      icon: const Icon(
                                        LucideIcons.calendarClock,
                                        size: 13,
                                      ),
                                      onPressed: () async {
                                        final rule = _store.rules
                                            .where((r) => r['id'] == ruleId)
                                            .firstOrNull;
                                        if (rule != null &&
                                            await editContactRule(
                                                  context,
                                                  _store,
                                                  rule,
                                                ) ==
                                                true &&
                                            mounted) {
                                          setState(() {});
                                        }
                                      },
                                      label: const Text('修改计划'),
                                    ),
                                    TextButton.icon(
                                      style: microPillStyle(color: pal.muted),
                                      icon: const Icon(LucideIcons.x, size: 13),
                                      onPressed: () async {
                                        if (await confirmAction(
                                              context,
                                              '取消这项计划？',
                                              '取消后将不再发送这项提醒或关心。',
                                              action: '取消计划',
                                            ) &&
                                            mounted) {
                                          _store.removeRule(ruleId);
                                          setState(() {});
                                        }
                                      },
                                      label: const Text('取消计划'),
                                    ),
                                  ],
                                ),
                              ),
                            if (row['proactive'] case final String reason)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: TextButton.icon(
                                  style: microPillStyle(color: pal.warmGold),
                                  icon: const Icon(LucideIcons.bell, size: 14),
                                  label: Text(
                                    reason,
                                    style: captionStyle(context),
                                  ),
                                  onPressed: () => _settings(3),
                                ),
                              ),
                            if (row['queued'] == 1)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(switch (state) {
                                  'complete' => '队列 · 发送成功',
                                  'streaming' => '队列 · 正在发送',
                                  'cancelled' => '队列 · 已取消',
                                  _ => '队列 · 发送失败',
                                }, style: captionStyle(context)),
                              ),
                            if (strayCode)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: TextButton.icon(
                                  style: microPillStyle(color: pal.accent),
                                  onPressed: () => setState(() {
                                    if (expanded) {
                                      _expandedReplies.remove(id);
                                    } else {
                                      _expandedReplies.add(id);
                                    }
                                  }),
                                  icon: Icon(
                                    expanded
                                        ? LucideIcons.chevronUp
                                        : LucideIcons.chevronDown,
                                    size: 17,
                                  ),
                                  label: Text(expanded ? '收起异常回复' : '查看原回复'),
                                ),
                              ),
                            if (sent != null) ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: TextButton.icon(
                                  style: microPillStyle(color: pal.accent),
                                  onPressed: () => setState(() {
                                    if (!_expandedMemories.remove(id)) {
                                      _expandedMemories.add(id);
                                    }
                                  }),
                                  icon: Icon(
                                    _expandedMemories.contains(id)
                                        ? LucideIcons.chevronUp
                                        : LucideIcons.chevronDown,
                                    size: 17,
                                  ),
                                  label: const Text('已发送给模型的记忆'),
                                ),
                              ),
                              if (_expandedMemories.contains(id))
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: _memoryReferences(
                                    partner['id'] as int,
                                    sent,
                                  ),
                                ),
                            ],
                            if (state == 'streaming')
                              Padding(
                                padding: EdgeInsets.only(
                                  top: text.isEmpty ? 0 : 8,
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    StatusPulseDot(color: accent, size: 7),
                                    SizedBox(width: 8),
                                    Text('正在回复', style: caption),
                                  ],
                                ),
                              ),
                            if (errored) ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  row['error'] as String? ?? '回复未完成。',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              if (row['operation_id'] != null)
                                TextButton(
                                  onPressed: canRetry ? () => _send(row) : null,
                                  child: const Text('重试'),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (!isUser && hasActions) actions,
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  int _memoryVersion(Record memory) => Object.hash(
    memory['type'],
    memory['label'],
    memory['body'],
    memory['shared_from'],
  );

  Widget _memoryReferences(int partnerId, Map<int, int> versions) {
    if (versions.isEmpty) return const Text('本次没有发送记忆。', style: caption);
    final ids = versions.keys.toList();
    final available = {
      for (final memory in _store.recallMemories(partnerId, ids: ids))
        memory['id'] as int: memory,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final id in ids)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: switch (available[id]) {
              final memory? when _memoryVersion(memory) == versions[id] =>
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        memory['label'] == ''
                            ? memory['type']
                            : memory['label'],
                        if (memory['scope'] == 'global') '共享总记忆',
                        if (memory['shared_from'] case final owner?)
                          '来源伙伴 $owner',
                      ].join(' · '),
                      style: caption,
                    ),
                    Text(memory['body'] as String, style: bodyText),
                  ],
                ),
              _ => const Text('该条记忆已不可用', style: caption),
            },
          ),
      ],
    );
  }
}

class _MessageChrome extends StatefulWidget {
  const _MessageChrome({required super.key, required this.builder});
  final Widget Function(bool showActions) builder;

  @override
  State<_MessageChrome> createState() => _MessageChromeState();
}

class _MessageChromeState extends State<_MessageChrome> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: Focus(
      canRequestFocus: false,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: widget.builder(_hovered || _focused),
    ),
  );
}

class _SidebarQuickChip extends StatelessWidget {
  const _SidebarQuickChip({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    return BloomTapScale(
      borderRadius: 10,
      hoverScale: 1.02,
      pressScale: 0.96,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        decoration: BoxDecoration(
          color: active ? pal.pillBg : pal.cardGlass,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? pal.accent.withValues(alpha: 0.32) : pal.hairline,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: active ? pal.accent : pal.muted),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: active ? pal.ink : pal.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
