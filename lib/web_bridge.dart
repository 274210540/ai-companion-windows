import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import 'agent_tools.dart';
import 'backup_archive.dart';
import 'chat.dart';
import 'contracts/m2_accounts_contract.dart';
import 'contracts/m3_workshop_contract.dart';
import 'contracts/m4_updater_contract.dart';
import 'legacy_importer.dart';
import 'proactive_scheduler.dart';
import 'profiles.dart';
import 'reply_text.dart';
import 'rp_card_codec.dart';
import 'rp_variables.dart';
import 'store.dart';
import 'theme_palette.dart';
import 'turn_completion.dart';
import 'updater.dart';

/// Secure loopback HTTP + SSE bridge allowing the native WebView2 shell
/// (`Astralis.exe`) to drive the exact same real SQLite [Store], saved
/// [FlutterSecureStorage] API keys, [OpenAiClient] streaming, M2 accounts /
/// migration / backups, M3 workshop / stage, and M4 updater as Flutter desktop.
class AstralisWebBridge {
  AstralisWebBridge({
    Store? store,
    required ThemeController themeController,
    required this.token,
    this.accounts,
    this.legacyImporter,
    this.backupArchive,
    this.updateService,
    this.vault = const FlutterSecureStorage(),
    this.client = const OpenAiClient(),
    this.catalog = const OpenAiCatalog(),
    this.proactiveTickInterval = const Duration(seconds: 15),
    this.installDrainTimeout = const Duration(seconds: 5),
    this.nowProvider = DateTime.now,
    this.onShutdown,
  }) : _fixedStore = store,
       // ignore: prefer_initializing_formals
       _themeController = themeController,
       assert(store != null || accounts != null) {
    _proactiveScheduler = ProactiveScheduler(
      storeProvider: () => _maybeStore,
      vault: vault,
      client: client,
      tickInterval: proactiveTickInterval,
      nowProvider: nowProvider,
    );
    if (accounts != null) {
      final prevDetached = accounts!.detached;
      accounts!.detached = () async {
        await _resetRuntimeForAccountChange(allowDetachingStoreCancel: true);
        if (prevDetached != null) await prevDetached();
      };
    }
  }

  final Store? _fixedStore;
  final ProfileManager? accounts;
  final LegacyImporter? legacyImporter;
  final BackupArchive? backupArchive;
  LocalUpdateService? updateService;
  ThemeController _themeController;
  ThemeController? _ownedTheme;
  final String token;
  final FlutterSecureStorage vault;
  final ChatClient client;
  final OpenAiCatalog catalog;
  final Duration proactiveTickInterval;
  final Duration installDrainTimeout;
  final DateTime Function() nowProvider;
  final Future<void> Function()? onShutdown;
  late final ProactiveScheduler _proactiveScheduler;

  Future<ProactiveDelivery?> tickProactive() => _proactiveScheduler.tick();

  Store? get _maybeStore => accounts != null ? accounts!.store : _fixedStore;
  Store get store {
    final s = _maybeStore;
    if (s == null) throw const _AccountLockedException();
    return s;
  }

  String? get _activeProfileId {
    if (accounts == null) return 'fixed';
    final prof = accounts!.listProfiles().where((p) => p.isActive).firstOrNull;
    return prof?.id;
  }

  _ReqBinding _captureBinding() {
    final s = store;
    return _ReqBinding(
      epoch: _sessionEpoch,
      profileId: _activeProfileId,
      store: s,
    );
  }

  bool _isBindingValid(_ReqBinding b) =>
      b.epoch == _sessionEpoch &&
      b.profileId == _activeProfileId &&
      identical(_maybeStore, b.store);

  Future<({_ReqBinding binding, Map<String, dynamic> body})?> _readBoundJson(
    HttpRequest req, {
    int? maxBytes,
  }) async {
    final binding = _captureBinding();
    final body = await _readJson(req, maxBytes: maxBytes);
    if (!_isBindingValid(binding)) {
      await _sendJson(req, {'error': 'account_changed'}, status: 409);
      return null;
    }
    return (binding: binding, body: body);
  }

  ThemeController get themeController => _themeController;

  void _syncThemeForActiveStore() {
    final s = _maybeStore;
    if (s == null) return;
    _ownedTheme?.dispose();
    _ownedTheme = ThemeController(storageDirectory: s.directory);
    _themeController = _ownedTheme!;
    if (updateService != null && accounts != null) {
      if (updateService is LocalUpdateService && _activeInstallToken == null) {
        (updateService as LocalUpdateService).attachStoreProvider(
          () => _maybeStore,
        );
      }
    }
    _proactiveScheduler.sync();
  }

  int? _activeInstallToken;
  int _installTokenSeq = 0;
  int _inFlightMutations = 0;
  Completer<void>? _mutationsDrained;
  bool _preparedForInstall = false;

  bool get isUpdateInstalling => _activeInstallToken != null;

  /// Throws if the install barrier is not actively held with zero in-flight mutations.
  void assertInstallBarrierHeld() {
    if (_activeInstallToken == null) {
      throw StateError('未持有更新安装锁，已中止备份与安装。');
    }
    if (_inFlightMutations > 0) {
      throw StateError('检测到仍有 $_inFlightMutations 个在途写入，已中止备份与安装。');
    }
    if (accounts != null && accounts!.hasInFlightOp) {
      throw StateError('检测到仍有在途账户操作，已中止备份与安装。');
    }
  }

  /// Stops all active chats, pending tool approvals, and proactive scheduling,
  /// locks out new mutations/account ops, and waits strictly for already-entered
  /// DB mutations to drain (aborting on timeout — NEVER continuing unsafely).
  Future<void> prepareForUpdateInstall() async {
    accounts?.updateInstallLocked = true;
    final sw = Stopwatch()..start();
    if (_inFlightMutations > 0) {
      final waiter = (_mutationsDrained ??= Completer<void>()).future;
      try {
        await waiter.timeout(installDrainTimeout);
      } on TimeoutException {
        throw StateError('仍有正在进行的数据写入未能在安全时间内完成，已中止更新安装，请稍后重试。');
      }
    }
    if (accounts != null && accounts!.hasInFlightOp) {
      final remain = installDrainTimeout - sw.elapsed;
      if (remain <= Duration.zero) {
        throw StateError('仍有正在进行的账户操作未完成，已中止更新安装，请稍后重试。');
      }
      try {
        await accounts!.waitForIdle(remain);
      } on TimeoutException {
        throw StateError('仍有正在进行的账户操作未能在安全时间内完成，已中止更新安装，请稍后重试。');
      }
    }
    if (_inFlightMutations > 0 || (accounts?.hasInFlightOp ?? false)) {
      throw StateError('检测到仍有在途写入或账户操作，已中止更新安装。');
    }
    _preparedForInstall = true;
    await _resetRuntimeForAccountChange(allowDetachingStoreCancel: true);
  }

  /// Restores account/mutation availability and proactive scheduling after an
  /// aborted/failed update install so the app remains fully functional.
  Future<void> recoverFromFailedUpdateInstall() async {
    accounts?.updateInstallLocked = false;
    if (!_preparedForInstall) return;
    _preparedForInstall = false;
    _proactiveScheduler.sync();
  }

  bool _allProfilesCompatibleWithCurrentSchema() {
    final mgr = accounts;
    if (mgr == null) return true;
    for (final pr in mgr.listProfiles()) {
      final root = mgr.dataRootFor(pr.id);
      if (!root.dbFile.existsSync()) continue;
      try {
        // P1 #13: Pure read-only PRAGMA user_version check — zero backup side-effects!
        final schemaVer = readDbSchemaVersionReadOnly(root);
        if (schemaVer != null && schemaVer > Store.schemaVersion) return false;
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  final _pendingSchemaConflicts = <String, RollbackDbConflict>{};
  int _sessionEpoch = 0;
  HttpServer? _server;
  Timer? _cleanupTimer;
  final _activeStreams = <int, _ActiveStreamHandle>{};
  final _pendingApprovals = <String, _PendingToolApproval>{};

  void _cancelPendingApprovals({int? sessionId, int? partnerId}) {
    final keys = _pendingApprovals.keys.toList();
    for (final k in keys) {
      final item = _pendingApprovals[k];
      if (item == null) continue;
      if (sessionId != null && item.sessionId != sessionId) continue;
      if (partnerId != null && item.partnerId != partnerId) continue;
      _pendingApprovals.remove(k);
      item.timer.cancel();
      if (!item.completer.isCompleted) {
        item.completer.complete(AgentApprovalOutcome.cancelled);
      }
    }
  }

  static ({int? value, bool clear}) _parseValidUntilField(
    Map<String, dynamic> body,
  ) {
    if (!body.containsKey('validUntil')) return (value: null, clear: false);
    final raw = body['validUntil'];
    if (raw == null) return (value: null, clear: true);
    if (raw is num) {
      final ms = raw.toInt();
      return ms > 0 ? (value: ms, clear: false) : (value: null, clear: true);
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return (value: null, clear: true);
      final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(trimmed);
      if (m != null) {
        final dt = DateTime(
          int.parse(m.group(1)!),
          int.parse(m.group(2)!),
          int.parse(m.group(3)!),
          23,
          59,
          59,
          999,
        );
        return (value: dt.millisecondsSinceEpoch, clear: false);
      }
      final parsed = DateTime.tryParse(trimmed);
      if (parsed != null) {
        return (value: parsed.millisecondsSinceEpoch, clear: false);
      }
    }
    return (value: null, clear: false);
  }

  final _rpInspectCache = <int, RequestInspectSnapshot>{};
  final _backupPreviews = <String, _StagedPreview>{};
  final _exportGrants = <String, _ExportGrant>{};
  late final Directory _exportsRoot = Directory(
    p.join(
      Directory.systemTemp.path,
      'astralis_exports_${pid}_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );

  void _deleteFileQuietly(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  void _clearExportGrants() {
    for (final g in _exportGrants.values) {
      _deleteFileQuietly(g.file);
    }
    _exportGrants.clear();
  }

  void _clearBackupPreviews() {
    for (final item in _backupPreviews.values) {
      _deleteFileQuietly(item.stagedFile);
    }
    _backupPreviews.clear();
  }

  void _purgeExpiredArtifacts() {
    final now = DateTime.now();
    _exportGrants.removeWhere((_, g) {
      if (now.isAfter(g.expiresAt) ||
          g.epoch != _sessionEpoch ||
          g.profileId != _activeProfileId) {
        _deleteFileQuietly(g.file);
        return true;
      }
      return false;
    });
    _backupPreviews.removeWhere((_, pv) {
      if (now.isAfter(pv.expiresAt) ||
          pv.epoch != _sessionEpoch ||
          pv.profileId != _activeProfileId) {
        _deleteFileQuietly(pv.stagedFile);
        return true;
      }
      return false;
    });
  }

  Future<void> _resetRuntimeForAccountChange({
    bool allowDetachingStoreCancel = false,
  }) async {
    _sessionEpoch++;
    _proactiveScheduler.stop();
    _cancelPendingApprovals();
    final handles = _activeStreams.values.toList();
    _activeStreams.clear();
    for (final h in handles) {
      await h.finalize(
        'cancelled',
        allowDetachingStoreCancel: allowDetachingStoreCancel,
      );
    }
    _rpInspectCache.clear();
    _clearExportGrants();
    _clearBackupPreviews();
  }

  int get port => _server!.port;
  Directory get _customMediaDir =>
      Directory(p.join(store.directory.path, 'custom_media'));

  Future<int> start({int port = 0}) async {
    if (_maybeStore != null) {
      _customMediaDir.createSync(recursive: true);
    }
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _cleanupTimer?.cancel();
    _cleanupTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _purgeExpiredArtifacts(),
    );
    _proactiveScheduler.sync();
    unawaited(_serve());
    return _server!.port;
  }

  Future<void> close() async {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _proactiveScheduler.dispose();
    await _resetRuntimeForAccountChange();
    try {
      if (_exportsRoot.existsSync()) _exportsRoot.deleteSync(recursive: true);
    } catch (_) {}
    _ownedTheme?.dispose();
    _ownedTheme = null;
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve() async {
    final server = _server;
    if (server == null) return;
    await for (final req in server) {
      unawaited(_handle(req));
    }
  }

  void _cors(HttpRequest req, HttpResponse res) {
    final origin = req.headers.value('origin');
    const allowed = {'https://astralis.app', 'http://127.0.0.1', 'null'};
    if (origin != null &&
        (allowed.contains(origin) || origin.startsWith('http://127.0.0.1:'))) {
      res.headers.set('Access-Control-Allow-Origin', origin);
    } else {
      res.headers.set('Access-Control-Allow-Origin', 'https://astralis.app');
    }
    res.headers.set('Vary', 'Origin');
    res.headers.set(
      'Access-Control-Allow-Methods',
      'GET, POST, PUT, DELETE, OPTIONS',
    );
    res.headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, X-Astralis-Token',
    );
  }

  bool _authorized(HttpRequest req) {
    final header = req.headers.value('x-astralis-token');
    final query = req.uri.queryParameters['token'];
    final supplied = header ?? query ?? '';
    if (supplied.length != token.length) return false;
    var diff = 0;
    for (var i = 0; i < token.length; i++) {
      diff |= supplied.codeUnitAt(i) ^ token.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _sendJson(
    HttpRequest req,
    Object body, {
    int status = HttpStatus.ok,
  }) async {
    final res = req.response;
    res.statusCode = status;
    res.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    _cors(req, res);
    res.write(jsonEncode(body));
    await res.close();
  }

  Future<Map<String, dynamic>> _readJson(
    HttpRequest req, {
    int? maxBytes,
  }) async {
    if (maxBytes != null && req.contentLength > maxBytes) {
      throw _PayloadTooLargeException(maxBytes);
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in req) {
      total += chunk.length;
      if (maxBytes != null && total > maxBytes) {
        throw _PayloadTooLargeException(maxBytes);
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return <String, dynamic>{};
    final text = utf8.decode(bytes);
    if (text.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const FormatException('Expected JSON object');
  }

  Future<void> _handle(HttpRequest req) async {
    var trackedMutation = false;
    try {
      if (req.method == 'OPTIONS') {
        _cors(req, req.response);
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }

      final path = req.uri.path;
      if (req.method == 'GET' && path == '/api/health') {
        final compat = _allProfilesCompatibleWithCurrentSchema();
        await _sendJson(req, {
          'ok': compat,
          'app': '星澜 · Astralis',
          'version': kCurrentAppVersion,
          'build': kCurrentBuildNumber,
          'schemaVersion': Store.schemaVersion,
          'allProfilesCompatible': compat,
        });
        return;
      }

      if (!_authorized(req)) {
        await _sendJson(req, {
          'error': 'unauthorized',
        }, status: HttpStatus.unauthorized);
        return;
      }

      final parts = path.split('/').where((s) => s.isNotEmpty).toList();

      // P0 #4: When an install transaction holds the lock, reject ALL mutating requests
      // (including duplicate /api/updater/install) with HTTP 409.
      if (_activeInstallToken != null && req.method != 'GET') {
        await _sendJson(
          req,
          {'error': 'update_installing', 'message': '正在准备安装更新，请稍候…'},
          status: HttpStatus.conflict,
        );
        return;
      }
      // Exclude /api/updater/install (the lock acquirer) and long-lived SSE
      // /api/chat/stream (already cancelled explicitly via _activeStreams) from
      // _inFlightMutations so prepareForUpdateInstall() never waits on itself.
      if (req.method != 'GET' &&
          path != '/api/updater/install' &&
          path != '/api/chat/stream') {
        trackedMutation = true;
        _inFlightMutations++;
      }

      // ---------------- M2 Accounts, Legacy Migration & Backup ----------------
      if (req.method == 'GET' && path == '/api/accounts') {
        await _sendJson(req, await _buildAccountsPayload());
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final name = (body['displayName'] as String? ?? '').trim();
        final pin = (body['pin'] as String?)?.trim();
        if (name.isEmpty) {
          await _sendJson(req, {'error': '账户名不能为空。'}, status: 400);
          return;
        }
        final created = await mgr.createProfile(
          displayName: name,
          pin: (pin == null || pin.isEmpty) ? null : pin,
        );
        await _sendJson(req, {
          'ok': true,
          'profile': _profileToJson(created),
          'accounts': await _buildAccountsPayload(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/switch') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final profileId = (body['profileId'] as String? ?? '').trim();
        final pin = body['pin'] as String?;
        final hadStore = _maybeStore != null;
        try {
          await mgr.switchProfile(profileId, pin: pin);
        } on NewerSchemaException catch (_) {
          RollbackDbConflict? conflict;
          try {
            conflict = detectRollbackDbConflict(
              mgr.dataRootFor(profileId),
              currentAppMaxSchema: Store.schemaVersion,
            );
            if (conflict != null) {
              _pendingSchemaConflicts[profileId] = conflict;
            }
          } catch (_) {}
          await _sendJson(
            req,
            {
              'error': 'newer_schema_conflict',
              'profileId': profileId,
              'message': '该账户数据库版本高于当前程序，请先恢复升级前快照或切换其他兼容账户。',
              if (conflict != null)
                'rollbackConflict': {
                  'currentAppMaxSchema': conflict.currentAppMaxSchema,
                  'detectedDbSchema': conflict.detectedDbSchema,
                  'newerMessagesCount': conflict.newerMessagesCount,
                  'newerMemoriesCount': conflict.newerMemoriesCount,
                  'preservedNewDbCopyPath': conflict.preservedNewDbCopyPath,
                  'preUpdateSnapshotPath': conflict.preUpdateSnapshotPath,
                },
            },
            status: HttpStatus.conflict,
          );
          return;
        }
        if (!hadStore) {
          await _resetRuntimeForAccountChange();
        }
        _syncThemeForActiveStore();
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
          if (_maybeStore != null) 'state': _buildState(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/lock') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        await mgr.lockActiveProfile();
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/pin') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final newPin = (body['newPin'] as String? ?? '').trim();
        final prev = body['previousPin'] as String?;
        await mgr.setActivePin(newPin, previous: prev);
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/rename') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final profileId = (body['profileId'] as String? ?? '').trim();
        final displayName = (body['displayName'] as String? ?? '').trim();
        await mgr.renameProfile(profileId, displayName);
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
        });
        return;
      }

      if (req.method == 'DELETE' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'accounts') {
        final mgr = accounts;
        if (mgr == null) {
          await _sendJson(req, {'error': 'accounts_disabled'}, status: 400);
          return;
        }
        final id = parts[2];
        final body = await _readJson(req);
        await mgr.deleteProfile(id, pin: body['pin'] as String?);
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
          if (_maybeStore != null) 'state': _buildState(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/migrate-legacy') {
        final mgr = accounts;
        final imp = legacyImporter;
        if (mgr == null || imp == null) {
          await _sendJson(req, {'error': 'migration_unavailable'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final name = (body['targetDisplayName'] as String? ?? '默认账户（已迁移）')
            .trim();
        final probe = await imp.probeLegacyData();
        if (!probe.detected) {
          await _sendJson(req, {'error': '未检测到可迁移的旧版数据库。'}, status: 404);
          return;
        }
        final result = await imp.migrateLegacyData(
          targetProfileName: name.isEmpty ? '默认账户（已迁移）' : name,
        );
        final hadStore = _maybeStore != null;
        await mgr.switchProfile(result.createdProfileId);
        if (!hadStore) {
          await _resetRuntimeForAccountChange();
        }
        _syncThemeForActiveStore();
        await _sendJson(req, {
          'ok': true,
          'result': {
            'createdProfileId': result.createdProfileId,
            'backupPath': result.backupPath,
            'migratedPartners': result.migratedPartners,
            'migratedMessages': result.migratedMessages,
          },
          'accounts': await _buildAccountsPayload(),
          if (_maybeStore != null) 'state': _buildState(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/accounts/dismiss-legacy') {
        final binding = _captureBinding();
        binding.store.setPreference('migration_seen', true);
        await _sendJson(req, {
          'ok': true,
          'accounts': await _buildAccountsPayload(),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/backup/export') {
        _purgeExpiredArtifacts();
        final svc = backupArchive;
        if (svc == null) {
          await _sendJson(req, {'error': 'backup_unavailable'}, status: 400);
          return;
        }
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final binding = bound.binding;
        final body = bound.body;
        final includeSecrets = body['includeSecrets'] == true;
        final password = (body['password'] as String?)?.trim();
        if (includeSecrets && (password == null || password.isEmpty)) {
          await _sendJson(req, {'error': '携带加密密钥导出时必须设置独立备份口令。'}, status: 400);
          return;
        }
        _exportsRoot.createSync(recursive: true);
        final ts = DateTime.now().millisecondsSinceEpoch;
        final fileName = 'astralis-backup-$ts.aipartner.zip';
        final outPath = p.join(_exportsRoot.path, fileName);
        final outFile = File(outPath);
        await svc.exportArchive(
          BackupExportRequest(
            destinationPath: outPath,
            includeEncryptedSecrets: includeSecrets,
            passphrase: includeSecrets ? password : null,
          ),
        );
        if (!_isBindingValid(binding)) {
          _deleteFileQuietly(outFile);
          await _sendJson(req, {'error': 'account_changed'}, status: 409);
          return;
        }
        final rng = Random.secure();
        final grantToken = List<int>.generate(
          16,
          (_) => rng.nextInt(256),
        ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        _exportGrants[grantToken] = _ExportGrant(
          file: outFile,
          fileName: fileName,
          profileId: binding.profileId,
          epoch: binding.epoch,
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        );
        final size = outFile.lengthSync();
        await _sendJson(req, {
          'ok': true,
          'fileName': fileName,
          'path': outPath,
          'sizeBytes': size,
          'downloadUrl':
              'http://127.0.0.1:$port/api/backup/download/${Uri.encodeComponent(fileName)}?token=$token&grant=$grantToken',
        });
        return;
      }

      if (req.method == 'GET' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'backup' &&
          parts[2] == 'download') {
        _purgeExpiredArtifacts();
        if (_maybeStore == null) {
          throw const _AccountLockedException();
        }
        final name = parts[3];
        final grantToken = (req.uri.queryParameters['grant'] ?? '').trim();
        final grant = _exportGrants[grantToken];
        if (grant == null ||
            grant.fileName != name ||
            grant.epoch != _sessionEpoch ||
            grant.profileId != _activeProfileId ||
            DateTime.now().isAfter(grant.expiresAt)) {
          await _sendJson(req, {
            'error': '下载凭证已失效或不属于当前账户，请重新导出。',
          }, status: HttpStatus.forbidden);
          return;
        }
        if (!grant.file.existsSync()) {
          _exportGrants.remove(grantToken);
          await _sendJson(req, {'error': 'not_found'}, status: 404);
          return;
        }
        req.response.headers.set(
          'Content-Disposition',
          'attachment; filename="$name"',
        );
        req.response.headers.contentType = ContentType('application', 'zip');
        _cors(req, req.response);
        await req.response.addStream(grant.file.openRead());
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/api/backup/preview') {
        _purgeExpiredArtifacts();
        final svc = backupArchive;
        if (svc == null) {
          await _sendJson(req, {'error': 'backup_unavailable'}, status: 400);
          return;
        }
        final bound = await _readBoundJson(req, maxBytes: 360 * 1024 * 1024);
        if (bound == null) return;
        final binding = bound.binding;
        final body = bound.body;
        final rawB64 = (body['dataBase64'] as String? ?? '').trim();
        if (rawB64.isEmpty) {
          await _sendJson(req, {'error': '未收到备份文件内容。'}, status: 400);
          return;
        }
        final b64 = rawB64.contains(',') ? rawB64.split(',').last : rawB64;
        final bytes = base64Decode(b64);
        if (bytes.length > 256 * 1024 * 1024) {
          await _sendJson(req, {
            'error': '备份文件超过 256 MB 上限。',
          }, status: HttpStatus.requestEntityTooLarge);
          return;
        }
        final exportsDir = binding.store.dataRoot.exportsDir;
        exportsDir.createSync(recursive: true);
        final previewId =
            'prev_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(99999)}';
        final staged = File(
          p.join(exportsDir.path, '$previewId.aipartner.zip'),
        );
        staged.writeAsBytesSync(bytes, flush: true);
        try {
          final preview = await svc.previewArchive(staged.path);
          if (!_isBindingValid(binding)) {
            _deleteFileQuietly(staged);
            await _sendJson(req, {'error': 'account_changed'}, status: 409);
            return;
          }
          _backupPreviews[previewId] = _StagedPreview(
            preview: preview,
            stagedFile: staged,
            profileId: binding.profileId,
            epoch: binding.epoch,
            expiresAt: DateTime.now().add(const Duration(minutes: 15)),
          );
          await _sendJson(req, {
            'previewId': previewId,
            'preview': {
              'formatVersion': preview.formatVersion,
              'sourceAppVersion': preview.sourceAppVersion,
              'sourceSchemaVersion': preview.sourceSchemaVersion,
              'exportedAt': preview.exportedAt.toIso8601String(),
              'includesEncryptedSecrets': preview.includesEncryptedSecrets,
              'crossDeviceRequiresReauth': preview.crossDeviceRequiresReauth,
              'partnerCount': preview.partnerCount,
              'sessionCount': preview.sessionCount,
              'messageCount': preview.messageCount,
              'memoryCount': preview.memoryCount,
              'conflictNotes': preview.conflictNotes,
            },
          });
        } catch (e) {
          _deleteFileQuietly(staged);
          rethrow;
        }
        return;
      }

      if (req.method == 'DELETE' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'backup' &&
          parts[2] == 'preview') {
        final previewId = parts[3];
        final removed = _backupPreviews.remove(previewId);
        if (removed != null) _deleteFileQuietly(removed.stagedFile);
        await _sendJson(req, {'ok': true});
        return;
      }

      if (req.method == 'POST' && path == '/api/backup/import') {
        _purgeExpiredArtifacts();
        final svc = backupArchive;
        if (svc == null) {
          await _sendJson(req, {'error': 'backup_unavailable'}, status: 400);
          return;
        }
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final binding = bound.binding;
        final body = bound.body;
        final previewId = (body['previewId'] as String? ?? '').trim();
        final entry = _backupPreviews.remove(previewId);
        if (entry == null ||
            entry.epoch != binding.epoch ||
            entry.profileId != binding.profileId ||
            DateTime.now().isAfter(entry.expiresAt)) {
          if (entry != null) _deleteFileQuietly(entry.stagedFile);
          await _sendJson(req, {'error': '预览已失效，请重新选择备份文件。'}, status: 400);
          return;
        }
        final password = (body['password'] as String?)?.trim();
        final targetName = (body['targetDisplayName'] as String? ?? '导入账户')
            .trim();
        try {
          final profile = await svc.importArchive(
            preview: entry.preview,
            strategy: BackupImportStrategy.asNewProfile,
            targetProfileName: targetName.isEmpty ? '导入账户' : targetName,
            passphrase: (password == null || password.isEmpty)
                ? null
                : password,
          );
          if (!_isBindingValid(binding)) {
            await _sendJson(req, {'error': 'account_changed'}, status: 409);
            return;
          }
          await _sendJson(req, {
            'ok': true,
            'profile': _profileToJson(profile),
            'accounts': await _buildAccountsPayload(),
            if (_maybeStore != null) 'state': _buildState(),
          });
        } finally {
          _deleteFileQuietly(entry.stagedFile);
        }
        return;
      }

      // ---------------- M4 Signed Auto-Updater ----------------
      if (req.method == 'GET' && path == '/api/updater/status') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {
            'currentVersion': '$kCurrentAppVersion+$kCurrentBuildNumber',
            'channel': 'stable',
            'phase': 'idle',
            'downloadProgress': 0,
            'manifest': null,
            'errorMessage': null,
            'rollbackConflict': null,
            'configured': false,
            'manifestSource': null,
            'betaChannelEnabled': false,
            'lastCheckedAt': null,
            'manualReleasesUrl':
                accounts?.manualReleasesUrl ?? kDefaultManualReleasesUrl,
          });
          return;
        }
        await _sendJson(req, _updateStateJsonWithMeta(svc));
        return;
      }

      if (req.method == 'PUT' && path == '/api/updater/channel') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {'error': 'updater_unavailable'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final ch = body['channel'] == 'beta'
            ? UpdateChannel.beta
            : UpdateChannel.stable;
        await svc.setChannel(ch);
        await _sendJson(req, _updateStateJsonWithMeta(svc));
        return;
      }

      if (req.method == 'POST' && path == '/api/updater/check') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {'error': 'updater_unavailable'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final background = body['background'] == true;
        await svc.checkForUpdates(background: background);
        await _sendJson(req, _updateStateJsonWithMeta(svc));
        return;
      }

      if (req.method == 'POST' && path == '/api/updater/download') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {'error': 'updater_unavailable'}, status: 400);
          return;
        }
        await svc.downloadAndVerify();
        await _sendJson(req, _updateStateJsonWithMeta(svc));
        return;
      }

      if (req.method == 'POST' && path == '/api/updater/remind-later') {
        final svc = updateService;
        if (svc != null) await svc.remindLater();
        await _sendJson(req, {
          'ok': true,
          if (svc != null) 'state': _updateStateJsonWithMeta(svc),
        });
        return;
      }

      if (req.method == 'POST' && path == '/api/updater/install') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {'error': 'updater_unavailable'}, status: 400);
          return;
        }
        if (_activeInstallToken != null) {
          await _sendJson(
            req,
            {'error': 'update_installing', 'message': '更新安装器已在启动中，请勿重复操作。'},
            status: HttpStatus.conflict,
          );
          return;
        }
        final myToken = ++_installTokenSeq;
        _activeInstallToken = myToken;
        try {
          await svc.launchInstallerAndExit();
        } on UpdateInstallBusyException catch (e) {
          await _sendJson(
            req,
            {'error': 'update_installing', 'message': e.message},
            status: HttpStatus.conflict,
          );
          return;
        } catch (_) {
          if (_activeInstallToken == myToken) {
            _activeInstallToken = null;
            await recoverFromFailedUpdateInstall();
          }
          rethrow;
        }
        await _sendJson(req, {'ok': true, 'exiting': true});
        return;
      }

      if (req.method == 'POST' && path == '/api/updater/restore-snapshot') {
        final svc = updateService;
        if (svc == null) {
          await _sendJson(req, {'error': 'updater_unavailable'}, status: 400);
          return;
        }
        final body = await _readJson(req);
        final targetProfileId = (body['profileId'] as String?)?.trim();
        if (targetProfileId != null &&
            targetProfileId.isNotEmpty &&
            accounts != null) {
          final targetRoot = accounts!.dataRootFor(targetProfileId);
          final cached = _pendingSchemaConflicts[targetProfileId];
          final conflict =
              cached ??
              detectRollbackDbConflict(
                targetRoot,
                currentAppMaxSchema: Store.schemaVersion,
              );
          if (conflict == null) {
            await _sendJson(req, {'error': 'no_conflict'}, status: 400);
            return;
          }
          await accounts!.restoreInactiveProfileSnapshot(
            targetProfileId,
            conflict,
          );
          _pendingSchemaConflicts.remove(targetProfileId);
          await _sendJson(req, {'ok': true, 'profileId': targetProfileId});
          return;
        }
        final conflict = svc.currentState().rollbackConflict;
        if (conflict == null) {
          await _sendJson(req, {'error': 'no_conflict'}, status: 400);
          return;
        }
        await svc.restoreSnapshotPreservingNewCopy(conflict);
        await _sendJson(req, {'ok': true});
        return;
      }

      // GET /api/state
      if (req.method == 'GET' && path == '/api/state') {
        await _sendJson(req, _buildState());
        return;
      }

      // GET /api/proactive/poll?sinceId=...
      if (req.method == 'GET' && path == '/api/proactive/poll') {
        final binding = _captureBinding();
        final s = binding.store;
        final sinceId = int.tryParse(req.uri.queryParameters['sinceId'] ?? '');
        final inbox = s.inbox;
        var latestId = 0;
        for (final row in inbox) {
          final mid = row['message_id'] as int;
          if (mid > latestId) latestId = mid;
        }
        final deliveries = sinceId == null
            ? const <Record>[]
            : inbox
                  .where((row) => (row['message_id'] as int) > sinceId)
                  .toList()
                  .reversed
                  .toList();
        await _sendJson(req, {
          'ok': true,
          'latestMessageId': latestId,
          'unread': s.unread,
          'options': s.contactOptions,
          'privacyMode': s.preference('privacy_mode'),
          'deliveries': [
            for (final d in deliveries)
              {
                'messageId': d['message_id'],
                'partnerId': d['partner_id'],
                'sessionId': d['session_id'],
                'partnerName': d['name'],
                'body': d['body'],
                'kind': d['kind'],
                'reason': d['reason'],
                'delivered': d['delivered'],
              },
          ],
        });
        return;
      }

      // PUT /api/proactive/options
      if (req.method == 'PUT' && path == '/api/proactive/options') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        if (body['privacyMode'] is bool) {
          s.setPreference('privacy_mode', body['privacyMode'] as bool);
        }
        final opts = body['options'] is Map
            ? Map<String, dynamic>.from(body['options'] as Map)
            : body;
        for (final entry in opts.entries) {
          if (!contactDefaults.containsKey(entry.key)) continue;
          final raw = entry.value;
          final val = raw is bool
              ? (raw ? 1 : 0)
              : (raw is num ? raw.toInt() : null);
          if (val != null) {
            s.option(entry.key, val);
          }
        }
        _proactiveScheduler.sync();
        await _sendJson(req, {
          'ok': true,
          'options': s.contactOptions,
          'privacyMode': s.preference('privacy_mode'),
        });
        return;
      }

      // POST /api/proactive/seen
      if (req.method == 'POST' && path == '/api/proactive/seen') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final sid = (bound.body['sessionId'] as num?)?.toInt();
        if (sid != null) {
          bound.binding.store.seen(sid);
        }
        await _sendJson(req, {
          'ok': true,
          'unread': bound.binding.store.unread,
        });
        return;
      }

      // GET /api/sessions/:partnerId/:sessionId/messages
      if (req.method == 'GET' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'sessions' &&
          parts[4] == 'messages') {
        final pid = int.parse(parts[2]);
        final sid = int.parse(parts[3]);
        final aroundRaw = req.uri.queryParameters['around'];
        final aroundId = aroundRaw == null ? null : int.tryParse(aroundRaw);
        if (aroundId != null) {
          final radiusRaw = req.uri.queryParameters['radius'];
          final radius = int.tryParse(radiusRaw ?? '') ?? 50;
          final rows = store.messagesAround(pid, sid, aroundId, radius: radius);
          if (rows == null) {
            await _sendJson(req, {
              'found': false,
              'deleted': true,
              'aroundId': aroundId,
              'messages': const [],
            });
            return;
          }
          await _sendJson(req, {
            'found': true,
            'aroundId': aroundId,
            'messages': [
              for (final r in rows)
                {
                  'id': r['id'],
                  'role': r['role'],
                  'body': r['body'],
                  'created': r['created'],
                  'state': r['state'],
                  'error': r['error'],
                  'toolSource': r['tool_source'],
                  'canRegenerate':
                      r['selected_version'] != null && r['tool_source'] == null,
                },
            ],
          });
          return;
        }
        final rows = store.messages(pid, sid, limit: 200);
        await _sendJson(req, {
          'messages': [
            for (final r in rows)
              {
                'id': r['id'],
                'role': r['role'],
                'body': r['body'],
                'created': r['created'],
                'state': r['state'],
                'error': r['error'],
                'toolSource': r['tool_source'],
                'canRegenerate':
                    r['selected_version'] != null && r['tool_source'] == null,
              },
          ],
        });
        return;
      }

      // POST /api/chat/stream (SSE)
      if (req.method == 'POST' && path == '/api/chat/stream') {
        await _handleChatStream(req);
        return;
      }

      // POST /api/chat/regenerate (SSE)
      if (req.method == 'POST' && path == '/api/chat/regenerate') {
        await _handleChatStream(req, regenerate: true);
        return;
      }

      // POST /api/chat/cancel
      if (req.method == 'POST' && path == '/api/chat/cancel') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final body = bound.body;
        final sid = (body['sessionId'] as num?)?.toInt();
        if (sid != null) {
          final h = _activeStreams[sid];
          if (h != null) await h.finalize('cancelled');
        }
        await _sendJson(req, {'ok': true});
        return;
      }

      // POST /api/partners
      if (req.method == 'POST' && path == '/api/partners') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final name = (body['name'] as String? ?? '').trim();
        final desc = (body['description'] as String? ?? '').trim();
        final avatarBytes = _decodeBase64Image(body['avatarBase64'] as String?);
        final pid = s.savePartner(null, {
          'name': name,
          'description': desc,
        }, avatar: avatarBytes);
        if (body['modelId'] is num) {
          s.assignModel(pid, (body['modelId'] as num).toInt());
        }
        final sid = s.newSession(pid);
        await _sendJson(req, {
          'id': pid,
          'sessionId': sid,
          'state': _buildState(),
        });
        return;
      }

      // PUT /api/partners/:id
      if (req.method == 'PUT' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'partners') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final pid = int.parse(parts[2]);
        final existing = s.partner(pid);
        if (existing == null) {
          await _sendJson(req, {'error': 'not_found'}, status: 404);
          return;
        }
        final body = bound.body;
        final currentPersona = persona(existing);
        final name = (body['name'] as String? ?? existing['name'] as String)
            .trim();
        final desc =
            (body['description'] as String? ??
                    personaDescription(currentPersona))
                .trim();
        final avatarBytes = _decodeBase64Image(body['avatarBase64'] as String?);
        final removeAvatar = body['removeAvatar'] == true;
        s.savePartner(
          pid,
          {...currentPersona, 'name': name, 'description': desc},
          avatar: avatarBytes,
          removeAvatar: removeAvatar,
        );
        if (body.containsKey('modelId')) {
          s.assignModel(
            pid,
            body['modelId'] == null ? null : (body['modelId'] as num).toInt(),
          );
        }
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // GET /api/partners/:id/deletion-preview
      if (req.method == 'GET' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'partners' &&
          parts[3] == 'deletion-preview') {
        final s = _captureBinding().store;
        final pid = int.parse(parts[2]);
        final partner = s.partner(pid);
        if (partner == null) {
          await _sendJson(req, {'error': '伙伴不存在。'}, status: 404);
          return;
        }
        final counts = s.deletionCounts(pid);
        await _sendJson(req, {
          'name': partner['name'],
          'sessions': counts.sessions,
          'memories': counts.memories,
        });
        return;
      }

      // DELETE /api/partners/:id
      if (req.method == 'DELETE' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'partners') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final pid = int.parse(parts[2]);
        final partner = s.partner(pid);
        if (partner == null) {
          await _sendJson(req, {'error': '伙伴不存在。'}, status: 404);
          return;
        }
        final sessions = s.sessions(pid).map((r) => r['id'] as int).toList();
        if (sessions.any(_activeStreams.containsKey)) {
          await _sendJson(req, {'error': '伙伴仍在回复或执行任务，请先停止。'}, status: 409);
          return;
        }
        final counts = s.deletionCounts(pid);
        final expected = bound.body;
        if (expected.isNotEmpty &&
            (expected['name'] != partner['name'] ||
                expected['sessions'] != counts.sessions ||
                expected['memories'] != counts.memories)) {
          await _sendJson(req, {'error': '伙伴资料已变化，请重新确认删除。'}, status: 409);
          return;
        }
        _cancelPendingApprovals(partnerId: pid);
        s.deletePartner(pid, cancelTools: false);
        for (final sid in sessions) {
          _rpInspectCache.remove(sid);
        }
        _proactiveScheduler.sync();
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // PUT /api/partners/:id/model
      if (req.method == 'PUT' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'partners' &&
          parts[3] == 'model') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final pid = int.parse(parts[2]);
        final body = bound.body;
        final mid = body['modelId'] == null
            ? null
            : (body['modelId'] as num).toInt();
        s.assignModel(pid, mid);
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // POST /api/partners/:id/sessions
      if (req.method == 'POST' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'partners' &&
          parts[3] == 'sessions') {
        final binding = _captureBinding();
        final pid = int.parse(parts[2]);
        final sid = binding.store.newSession(pid);
        await _sendJson(req, {'sessionId': sid, 'state': _buildState()});
        return;
      }

      // PUT /api/sessions/:partnerId/:sessionId
      if (req.method == 'PUT' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'sessions') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final pid = int.parse(parts[2]);
        final sid = int.parse(parts[3]);
        final s = bound.binding.store;
        if (!s.ownsSession(pid, sid)) {
          await _sendJson(req, {'error': '会话不存在。'}, status: 404);
          return;
        }
        final title = bound.body['title'];
        if (title is! String) {
          await _sendJson(req, {'error': '请提供会话名称。'}, status: 400);
          return;
        }
        s.renameSession(pid, sid, title);
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // DELETE /api/sessions/:partnerId/:sessionId
      if (req.method == 'DELETE' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'sessions') {
        final binding = _captureBinding();
        final pid = int.parse(parts[2]);
        final sid = int.parse(parts[3]);
        if (!binding.store.ownsSession(pid, sid)) {
          await _sendJson(req, {'error': '会话不存在。'}, status: 404);
          return;
        }
        if (_activeStreams.containsKey(sid)) {
          await _sendJson(req, {'error': '会话仍在回复或执行任务，请先停止。'}, status: 409);
          return;
        }
        _cancelPendingApprovals(sessionId: sid);
        binding.store.deleteSession(pid, sid);
        _rpInspectCache.remove(sid);
        _proactiveScheduler.sync();
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // Resolve the message in the active store, never from browser-supplied text.
      if (req.method == 'POST' && path == '/api/memories/from-message') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final pid = body['partnerId'] as int;
        final sid = body['sessionId'] as int;
        if (s.isRpSession(sid)) {
          await _sendJson(req, {
            'error': '剧本会话已硬隔离，禁止写入现实长期记忆。',
          }, status: HttpStatus.forbidden);
          return;
        }
        final item = s.candidate(pid, sid, body['messageId'] as int);
        if (item['state'] == 'pending') {
          s.saveMemory(
            pid,
            item['id'] as int,
            item['type'] as String,
            item['label'] as String,
            item['body'] as String,
          );
        }
        await _sendJson(req, {'id': item['id'], 'state': _buildState()});
        return;
      }

      // POST /api/memories
      if (req.method == 'POST' && path == '/api/memories') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final pid = (body['partnerId'] as num).toInt();
        final type = (body['type'] as String? ?? '喜好／雷点');
        final safeType = memoryTypes.contains(type) ? type : memoryTypes.first;
        final label = (body['label'] as String? ?? '').trim();
        final text = (body['body'] as String? ?? '').trim();
        final confirmed = body['confirmed'] != false;
        final pinned = body['pinned'] == true;
        final eventDay = (body['eventDay'] as String?)?.trim();
        final validUntilSpec = _parseValidUntilField(body);
        final replaceId = (body['replaceId'] as num?)?.toInt();
        final keepBoth = body['keepBoth'] == true;
        try {
          final id = s.saveMemory(
            pid,
            null,
            safeType,
            label,
            text,
            confirmed: confirmed,
            pinned: pinned,
            eventDay: eventDay == null || eventDay.isEmpty ? null : eventDay,
            validUntil: validUntilSpec.value,
            clearValidUntil: validUntilSpec.clear,
            replaceId: replaceId,
            keepBoth: keepBoth,
          );
          await _sendJson(req, {'id': id, 'state': _buildState()});
        } on MemoryConflict catch (c) {
          final isSimilar = c.existing['similar'] == 1;
          await _sendJson(req, {
            'error': isSimilar
                ? '发现相似的已确认记忆，可选择覆盖旧星辰或同时保留。'
                : '已存在相同标签的已确认记忆，可选择覆盖旧星辰、同时保留或修改标签。',
            'code': 'memory_conflict',
            'conflictKind': isSimilar ? 'similar' : 'same_label',
            'canKeepBoth': true,
            'conflict': {
              'id': c.existing['id'],
              'label': c.existing['label'] ?? '',
              'body': c.existing['body'] ?? '',
            },
          }, status: HttpStatus.conflict);
        } on ArgumentError catch (e) {
          await _sendJson(req, {
            'error': e.message?.toString() ?? '请检查记忆内容、类型和标签。',
          }, status: HttpStatus.badRequest);
        }
        return;
      }

      // PUT /api/memories/:partnerId/:id/confirm
      if (req.method == 'PUT' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'memories' &&
          parts[4] == 'confirm') {
        final binding = _captureBinding();
        if (!_isBindingValid(binding)) {
          await _sendJson(req, {
            'error': 'account_changed',
          }, status: HttpStatus.conflict);
          return;
        }
        final s = binding.store;
        final pid = int.parse(parts[2]);
        final mid = int.parse(parts[3]);
        final row = s
            .memories(pid, confirmed: false)
            .where((m) => m['id'] == mid)
            .firstOrNull;
        if (row != null) {
          s.saveMemory(
            pid,
            mid,
            row['type'] as String,
            row['label'] as String? ?? '',
            row['body'] as String,
            confirmed: true,
          );
        }
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // PUT /api/memories/:partnerId/:id
      if (req.method == 'PUT' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'memories') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final pid = int.parse(parts[2]);
        final mid = int.parse(parts[3]);
        final existing = s
            .memories(pid, confirmed: false)
            .where((m) => m['id'] == mid)
            .firstOrNull;
        if (existing == null) {
          await _sendJson(req, {
            'error': '记忆不存在或已删除。',
          }, status: HttpStatus.notFound);
          return;
        }
        final rawType = body['type'] as String? ?? (existing['type'] as String);
        if (!memoryTypes.contains(rawType)) {
          await _sendJson(req, {
            'error': '无效的记忆类型：$rawType',
          }, status: HttpStatus.badRequest);
          return;
        }
        final label =
            (body.containsKey('label')
                    ? (body['label'] as String? ?? '')
                    : (existing['label'] as String? ?? ''))
                .trim();
        final text =
            (body.containsKey('body')
                    ? (body['body'] as String? ?? '')
                    : (existing['body'] as String? ?? ''))
                .trim();
        final confirmed = body.containsKey('confirmed')
            ? body['confirmed'] == true
            : existing['state'] == 'confirmed';
        final pinned = body.containsKey('pinned')
            ? body['pinned'] == true
            : existing['pinned'] == 1;
        final String? eventDay = body.containsKey('eventDay')
            ? (body['eventDay'] as String? ?? '').trim()
            : null;
        final validUntilSpec = _parseValidUntilField(body);
        final replaceId = (body['replaceId'] as num?)?.toInt();
        final keepBoth = body['keepBoth'] == true;
        try {
          s.saveMemory(
            pid,
            mid,
            rawType,
            label,
            text,
            confirmed: confirmed,
            pinned: pinned,
            eventDay: eventDay,
            validUntil: validUntilSpec.value,
            clearValidUntil: validUntilSpec.clear,
            replaceId: replaceId,
            keepBoth: keepBoth,
          );
          await _sendJson(req, {'ok': true, 'id': mid, 'state': _buildState()});
        } on MemoryConflict catch (c) {
          final isSimilar = c.existing['similar'] == 1;
          await _sendJson(req, {
            'error': isSimilar
                ? '发现相似的已确认记忆，可选择覆盖旧星辰或同时保留。'
                : '已存在相同标签的已确认记忆，可选择覆盖旧星辰、同时保留或修改标签。',
            'code': 'memory_conflict',
            'conflictKind': isSimilar ? 'similar' : 'same_label',
            'canKeepBoth': true,
            'conflict': {
              'id': c.existing['id'],
              'label': c.existing['label'] ?? '',
              'body': c.existing['body'] ?? '',
            },
          }, status: HttpStatus.conflict);
        } on StateError catch (e) {
          await _sendJson(req, {
            'error': e.message,
          }, status: HttpStatus.notFound);
        } on ArgumentError catch (e) {
          await _sendJson(req, {
            'error': e.message?.toString() ?? '请检查记忆内容、类型和标签。',
          }, status: HttpStatus.badRequest);
        }
        return;
      }

      // DELETE /api/memories/:partnerId/:id
      if (req.method == 'DELETE' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'memories') {
        final binding = _captureBinding();
        if (!_isBindingValid(binding)) {
          await _sendJson(req, {
            'error': 'account_changed',
          }, status: HttpStatus.conflict);
          return;
        }
        final pid = int.parse(parts[2]);
        final mid = int.parse(parts[3]);
        binding.store.deleteMemory(pid, mid);
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // PUT /api/permissions/global
      if (req.method == 'PUT' && path == '/api/permissions/global') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        _cancelPendingApprovals();
        final s = bound.binding.store;
        final nextEnabled = bound.body['enabled'] == true;
        s.tools.setEnabled(nextEnabled);
        if (nextEnabled) {
          // Only seeds missing capability rows on never-configured legacy DBs;
          // never overrides explicit user disables (enabled=0).
          s.tools.ensureDefaultCapabilitiesEnabled();
        }
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // PUT /api/permissions/capabilities
      if (req.method == 'PUT' && path == '/api/permissions/capabilities') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        _cancelPendingApprovals();
        final s = bound.binding.store;
        final capsMap = bound.body['capabilities'];
        if (capsMap is Map) {
          for (final entry in capsMap.entries) {
            final cap = Capability.values
                .where((c) => c.name == entry.key)
                .firstOrNull;
            if (cap != null) {
              final on = entry.value == true;
              s.tools.configure(cap, on: on, demoScope: on);
            }
          }
        } else if (bound.body['capability'] is String) {
          final capName = bound.body['capability'] as String;
          final cap = Capability.values
              .where((c) => c.name == capName)
              .firstOrNull;
          if (cap == null) {
            await _sendJson(req, {
              'error': '未知能力项：$capName',
            }, status: HttpStatus.badRequest);
            return;
          }
          final on = bound.body['enabled'] == true;
          s.tools.configure(cap, on: on, demoScope: on);
        }
        s.setPreference('web_tool_caps_initialized', true);
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // GET /api/tools/runs
      if (req.method == 'GET' && path == '/api/tools/runs') {
        final binding = _captureBinding();
        final pidParam = req.uri.queryParameters['partnerId'];
        final pid = pidParam == null ? null : int.tryParse(pidParam);
        final rows = binding.store.tools.runs(partner: pid);
        await _sendJson(req, {
          'runs': [
            for (final r in rows)
              {
                'id': r['id'],
                'partnerId': r['partner_id'],
                'partnerName': r['name'] ?? '',
                'action': r['action'] ?? '',
                'decision': r['decision'] ?? '',
                'reason': r['reason'] ?? '',
                'started': r['started'],
                'finished': r['finished'],
              },
          ],
        });
        return;
      }

      // POST /api/tools/approvals/:approvalId
      if (req.method == 'POST' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'tools' &&
          parts[2] == 'approvals') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final approvalId = parts[3];
        final pending = _pendingApprovals.remove(approvalId);
        if (pending == null || !_isBindingValid(pending.binding)) {
          await _sendJson(req, {
            'error': '该工具授权请求已过期或已处理。',
          }, status: HttpStatus.notFound);
          return;
        }
        pending.timer.cancel();
        final approved = bound.body['approved'] == true;
        if (!pending.completer.isCompleted) {
          pending.completer.complete(
            approved
                ? AgentApprovalOutcome.approved
                : AgentApprovalOutcome.denied,
          );
        }
        await _sendJson(req, {'ok': true, 'approved': approved});
        return;
      }

      // PUT /api/permissions/:partnerId
      if (req.method == 'PUT' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'permissions') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final pid = int.parse(parts[2]);
        _cancelPendingApprovals(partnerId: pid);
        final body = bound.body;
        final modeName = body['mode'] as String? ?? 'ask';
        final requestedChatOnly =
            body['chatOnly'] == true || modeName == 'chat_only';
        if (requestedChatOnly) {
          s.chatOnly(pid);
        } else {
          final mode = PermissionMode.values.firstWhere(
            (m) => m.name == modeName,
            orElse: () => PermissionMode.ask,
          );
          final allowedCapNames = {for (final c in Capability.values) c.name};
          final currentBlocked = s.tools.blocked(pid);
          final Set<String> blockedSet;
          if (body['blocked'] is List) {
            blockedSet = (body['blocked'] as List)
                .whereType<String>()
                .where(allowedCapNames.contains)
                .toSet();
            s.clearPreChatOnlyBlocked(pid);
          } else if (allowedCapNames.every(currentBlocked.contains)) {
            // Leaving explicit chatOnly mode restores prior per-capability blocks.
            blockedSet = s.takePreChatOnlyBlocked(pid);
          } else {
            blockedSet = currentBlocked;
          }
          s.tools.setPartner(pid, mode, blockedSet);
        }
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // POST /api/providers/test
      if (req.method == 'POST' && path == '/api/providers/test') {
        final body = await _readJson(req);
        final base = (body['base'] as String? ?? '').trim();
        final secret = (body['apiKey'] as String? ?? '').trim();
        final models = await catalog.fetch(base, secret);
        await _sendJson(req, {
          'ok': true,
          'models': [
            for (final m in models) {'id': m.id, 'name': m.name},
          ],
        });
        return;
      }

      // POST /api/providers
      if (req.method == 'POST' && path == '/api/providers') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final binding = bound.binding;
        final body = bound.body;
        final name = (body['name'] as String? ?? '').trim();
        final base = (body['base'] as String? ?? '').trim();
        final secret = (body['apiKey'] as String? ?? '').trim();
        final selectedModels = (body['models'] as List? ?? const [])
            .whereType<String>()
            .toList();
        final ref =
            'provider_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(99999)}';
        final secretKey = binding.store.dataRoot.secretKey(ref);
        if (secret.isNotEmpty) {
          await vault.write(key: secretKey, value: secret);
        }
        if (!_isBindingValid(binding)) {
          if (secret.isNotEmpty) {
            try {
              await vault.delete(key: secretKey);
            } catch (_) {}
          }
          await _sendJson(req, {'error': 'account_changed'}, status: 409);
          return;
        }
        final pid = binding.store.saveProvider(
          name: name,
          kind: 'openai_compatible',
          base: base,
          reference: ref,
          enabled: true,
          models: [
            for (final id in selectedModels)
              CatalogModel(
                id,
                name: id,
                enabled: true,
                source: 'manual',
                fetchedAt: DateTime.now().millisecondsSinceEpoch,
              ),
          ],
          checkedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await _sendJson(req, {'id': pid, 'state': _buildState()});
        return;
      }

      // DELETE /api/providers/:id
      if (req.method == 'DELETE' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'providers') {
        final binding = _captureBinding();
        final id = int.parse(parts[2]);
        final row = binding.store
            .providers()
            .where((p) => p['id'] == id)
            .firstOrNull;
        String? secretKey;
        if (row != null) {
          final ref = row['secret_ref'] as String?;
          if (ref != null && ref.isNotEmpty) {
            secretKey = binding.store.dataRoot.secretKey(ref);
          }
          // Delete DB row synchronously on the bound store before any await
          // so account switches can never cause another account's provider to be deleted.
          binding.store.deleteProvider(id);
        }
        if (secretKey != null) {
          await vault.delete(key: secretKey);
        }
        if (!_isBindingValid(binding)) {
          await _sendJson(req, {'error': 'account_changed'}, status: 409);
          return;
        }
        await _sendJson(req, {'ok': true, 'state': _buildState()});
        return;
      }

      // PUT /api/ui-prefs
      if (req.method == 'PUT' && path == '/api/ui-prefs') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final body = bound.body;
        if (body['palette'] is String) {
          final pName = body['palette'] as String;
          for (final id in AppPaletteId.values) {
            if (id.name == pName) {
              themeController.selectPalette(id);
              break;
            }
          }
        }
        if (body['wallpaperId'] is String) {
          themeController.selectWallpaper(
            body['wallpaperId'] as String,
            customPath: body['customWallpaperPath'] as String?,
          );
        }
        if (body['wallpaperFit'] is String) {
          themeController.setWallpaperFit(body['wallpaperFit'] as String);
        }
        if (body['wallpaperMotion'] is String) {
          themeController.setWallpaperMotion(body['wallpaperMotion'] as String);
        }
        if (body['veilStrength'] is num) {
          themeController.setVeilStrength(
            (body['veilStrength'] as num).toDouble(),
          );
        }
        if (body['enabledFx'] is List) {
          final desired = (body['enabledFx'] as List)
              .whereType<String>()
              .toSet();
          themeController.clearFx();
          for (final key in desired) {
            themeController.toggleFx(key);
          }
        }
        if (body['fxIntensity'] is num) {
          themeController.setFxIntensity(
            (body['fxIntensity'] as num).toDouble(),
          );
        }
        if (body['showDeskPet'] is bool) {
          themeController.setShowDeskPet(body['showDeskPet'] as bool);
        }
        if (body['partnerChibis'] is Map) {
          final map = body['partnerChibis'] as Map;
          for (final entry in map.entries) {
            final pid = int.tryParse(entry.key.toString());
            if (pid != null) {
              themeController.setPartnerChibi(pid, entry.value?.toString());
            }
          }
        }
        await _sendJson(req, {'ok': true, 'uiPrefs': _uiPrefsJson()});
        return;
      }

      // POST /api/upload/media
      if (req.method == 'POST' && path == '/api/upload/media') {
        final bound = await _readBoundJson(req, maxBytes: 24 * 1024 * 1024);
        if (bound == null) return;
        final body = bound.body;
        final mediaDir = Directory(
          p.join(bound.binding.store.directory.path, 'custom_media'),
        );
        final rawName = p.basename(body['name'] as String? ?? 'upload.png');
        final ext = p.extension(rawName).toLowerCase();
        const okExts = {
          '.png',
          '.jpg',
          '.jpeg',
          '.webp',
          '.gif',
          '.mp4',
          '.webm',
        };
        final safeExt = okExts.contains(ext) ? ext : '.png';
        final dataUrl = body['dataUrl'] as String? ?? '';
        final b64 = dataUrl.contains(',') ? dataUrl.split(',').last : dataUrl;
        final bytes = base64Decode(b64);
        final fileName =
            'media_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(9999)}$safeExt';
        mediaDir.createSync(recursive: true);
        File(p.join(mediaDir.path, fileName)).writeAsBytesSync(bytes);
        await _sendJson(req, {
          'name': fileName,
          'url': 'http://127.0.0.1:$port/api/media/$fileName?token=$token',
        });
        return;
      }

      // GET /api/avatars/:name
      if (req.method == 'GET' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'avatars') {
        final name = parts[2];
        if (name.contains('..') || name.contains('/') || name.contains('\\')) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final file = store.avatarFile(name);
        await _serveFile(req, file);
        return;
      }

      // GET /api/media/:name
      if (req.method == 'GET' &&
          parts.length == 3 &&
          parts[0] == 'api' &&
          parts[1] == 'media') {
        final name = parts[2];
        if (name.contains('..') || name.contains('/') || name.contains('\\')) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final file = File(p.join(_customMediaDir.path, name));
        await _serveFile(req, file);
        return;
      }

      // GET /api/rp/assets
      if (req.method == 'GET' && path == '/api/rp/assets') {
        final ws = RpStoreWorkshop(store);
        final kindName = req.uri.queryParameters['kind'];
        final kinds = kindName == null
            ? RpAssetKind.values
            : RpAssetKind.values.where((k) => k.name == kindName);
        await _sendJson(req, {
          'assets': [
            for (final kind in kinds)
              for (final a in ws.listAssets(kind))
                {
                  'id': a.id,
                  'kind': a.kind.name,
                  'name': a.name,
                  'subtitle': a.subtitle,
                  'specTag': a.specTag,
                  'boundSessionCount': a.boundSessionCount,
                },
          ],
        });
        return;
      }

      // POST /api/rp/import (Base64 upload only with strict size & magic-byte validation)
      if (req.method == 'POST' && path == '/api/rp/import') {
        final bound = await _readBoundJson(req, maxBytes: 24 * 1024 * 1024);
        if (bound == null) return;
        final binding = bound.binding;
        final body = bound.body;
        final rawB64 = (body['dataBase64'] as String? ?? '').trim();
        final fileName = p.basename(
          (body['fileName'] as String? ?? 'card.json').trim(),
        );
        if (rawB64.isEmpty) {
          await _sendJson(req, {
            'error': '请通过文件选择器上传 .png 或 .json 角色卡（出于安全原因不接受任意本地路径）。',
          }, status: 400);
          return;
        }
        final ext = p.extension(fileName).toLowerCase();
        if (ext != '.png' && ext != '.json') {
          await _sendJson(req, {
            'error': '仅支持导入 .png 或 .json 角色卡。',
          }, status: 400);
          return;
        }
        const maxBytes = 16 * 1024 * 1024;
        final b64 = rawB64.contains(',') ? rawB64.split(',').last : rawB64;
        if (b64.length > (maxBytes * 4 ~/ 3) + 128) {
          await _sendJson(req, {'error': '角色卡文件超过 16 MB 上限。'}, status: 400);
          return;
        }
        final bytes = base64Decode(b64);
        if (bytes.isEmpty || bytes.length > maxBytes) {
          await _sendJson(req, {'error': '角色卡文件大小无效（上限 16 MB）。'}, status: 400);
          return;
        }
        if (ext == '.png') {
          const pngSig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
          if (bytes.length < 8 ||
              !List.generate(
                8,
                (i) => bytes[i] == pngSig[i],
              ).every((ok) => ok)) {
            await _sendJson(req, {'error': '无效的 PNG 图片文件头。'}, status: 400);
            return;
          }
        } else {
          try {
            jsonDecode(utf8.decode(bytes));
          } catch (_) {
            await _sendJson(req, {'error': '无效的 UTF-8 JSON 角色卡。'}, status: 400);
            return;
          }
        }
        final ws = RpStoreWorkshop(binding.store);
        final exportsDir = binding.store.dataRoot.exportsDir;
        exportsDir.createSync(recursive: true);
        final staged = File(
          p.join(
            exportsDir.path,
            'rp_import_${DateTime.now().microsecondsSinceEpoch}$ext',
          ),
        );
        staged.writeAsBytesSync(bytes, flush: true);
        late final RpAssetSummary imported;
        try {
          imported = await ws.importCharacterCard(staged.path);
        } finally {
          _deleteFileQuietly(staged);
        }
        if (!_isBindingValid(binding)) {
          await _sendJson(req, {'error': 'account_changed'}, status: 409);
          return;
        }
        await _sendJson(req, {
          'ok': true,
          'asset': {
            'id': imported.id,
            'kind': imported.kind.name,
            'name': imported.name,
            'subtitle': imported.subtitle,
            'specTag': imported.specTag,
          },
        });
        return;
      }

      // POST /api/rp/characters/:id/vars
      if (req.method == 'POST' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'characters' &&
          parts[4] == 'vars') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final charId = int.parse(parts[3]);
        final varName = (body['name'] as String? ?? '').trim();
        if (varName.isEmpty) {
          await _sendJson(req, {'error': '变量名不能为空。'}, status: 400);
          return;
        }
        final def = RpVarDef(
          name: varName,
          type: (body['type'] as String? ?? 'int').trim(),
          defaultValue: body['defaultValue'] ?? body['default'] ?? 0,
          label: (body['label'] as String?)?.trim(),
          min: body['min'] as num?,
          max: body['max'] as num?,
          showOnHud: body['showOnHud'] != false,
          hudKind: body['hudKind'] == 'bar'
              ? RpHudMetricKind.bar
              : RpHudMetricKind.badge,
        );
        final id = s.saveRpVarSchema(charId, def);
        await _sendJson(req, {'ok': true, 'id': id});
        return;
      }

      // POST /api/rp/worldbooks
      if (req.method == 'POST' && path == '/api/rp/worldbooks') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final name = (body['name'] as String? ?? '').trim();
        if (name.isEmpty) {
          await _sendJson(req, {'error': '世界书名称不能为空。'}, status: 400);
          return;
        }
        final wbId = s.saveRpWorldbook(
          name: name,
          description: (body['description'] as String? ?? '').trim(),
          scanDepth: (body['scanDepth'] as num?)?.toInt() ?? 6,
          tokenBudget: (body['tokenBudget'] as num?)?.toInt() ?? 1500,
        );
        for (final raw in (body['entries'] as List? ?? const [])) {
          if (raw is Map) {
            s.addRpWorldbookEntry(
              wbId,
              ImportedWorldbookEntry(
                title: (raw['title'] as String? ?? '条目').trim(),
                keys: (raw['keys'] as List? ?? const [])
                    .whereType<String>()
                    .toList(),
                secondaryKeys: (raw['secondaryKeys'] as List? ?? const [])
                    .whereType<String>()
                    .toList(),
                content: raw['content'] as String? ?? '',
                constant: raw['constant'] == true,
                enabled: raw['enabled'] != false,
              ),
            );
          }
        }
        await _sendJson(req, {'ok': true, 'id': wbId});
        return;
      }

      // POST /api/rp/presets
      if (req.method == 'POST' && path == '/api/rp/presets') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final name = (body['name'] as String? ?? '').trim();
        if (name.isEmpty) {
          await _sendJson(req, {'error': '预设名称不能为空。'}, status: 400);
          return;
        }
        final id = s.saveRpPreset(
          name: name,
          params: body['params'] is Map
              ? Map<String, Object?>.from(body['params'] as Map)
              : const {'temperature': 0.85, 'top_p': 0.92},
          prompts: [
            for (final item in (body['prompts'] as List? ?? const []))
              if (item is Map) Map<String, Object?>.from(item),
          ],
        );
        await _sendJson(req, {'ok': true, 'id': id});
        return;
      }

      // POST /api/rp/personas
      if (req.method == 'POST' && path == '/api/rp/personas') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final name = (body['name'] as String? ?? '').trim();
        if (name.isEmpty) {
          await _sendJson(req, {'error': '玩家人设名称不能为空。'}, status: 400);
          return;
        }
        final id = s.saveRpPersona(
          name: name,
          description: (body['description'] as String? ?? '').trim(),
        );
        await _sendJson(req, {'ok': true, 'id': id});
        return;
      }

      // DELETE /api/rp/assets/:kind/:id
      if (req.method == 'DELETE' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'assets') {
        final binding = _captureBinding();
        final kind = RpAssetKind.values.firstWhere(
          (k) => k.name == parts[3],
          orElse: () => throw const FormatException('未知素材类型'),
        );
        final id = int.parse(parts[4]);
        try {
          await RpStoreWorkshop(binding.store).deleteAsset(kind, id);
          if (!_isBindingValid(binding)) {
            await _sendJson(req, {'error': 'account_changed'}, status: 409);
            return;
          }
          await _sendJson(req, {'ok': true});
        } on StateError catch (e) {
          await _sendJson(req, {
            'error': e.message,
          }, status: HttpStatus.conflict);
        }
        return;
      }

      // PUT /api/rp/stage/:sessionId/binding
      if (req.method == 'PUT' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'stage' &&
          parts[4] == 'binding') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final sid = int.parse(parts[3]);
        if (!s.isRpSession(sid)) {
          await _sendJson(req, {'error': 'not_rp_session'}, status: 404);
          return;
        }
        if (body['pinMode'] is String) {
          s.setRpPinMode(
            sid,
            body['pinMode'] == 'followGlobal'
                ? RpPinMode.followGlobal
                : RpPinMode.pinned,
          );
        }
        if (body.containsKey('worldbookId') ||
            body.containsKey('presetId') ||
            body.containsKey('personaId')) {
          s.updateRpSessionAssets(
            sid,
            worldbookId: (body['worldbookId'] as num?)?.toInt(),
            clearWorldbook:
                body.containsKey('worldbookId') && body['worldbookId'] == null,
            presetId: (body['presetId'] as num?)?.toInt(),
            clearPreset:
                body.containsKey('presetId') && body['presetId'] == null,
            personaId: (body['personaId'] as num?)?.toInt(),
            clearPersona:
                body.containsKey('personaId') && body['personaId'] == null,
          );
        }
        if (body['allowSharedMemory'] is bool) {
          s.setRpAllowSharedMemory(sid, body['allowSharedMemory'] == true);
        }
        await _sendJson(req, {'ok': true});
        return;
      }

      // POST /api/rp/stage/:sessionId/checkpoint
      if (req.method == 'POST' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'stage' &&
          parts[4] == 'checkpoint') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final sid = int.parse(parts[3]);
        final label = (body['label'] as String? ?? '手动检查点').trim();
        s.markRpCheckpoint(sid, label.isEmpty ? '手动检查点' : label);
        await _sendJson(req, {'ok': true});
        return;
      }

      // POST /api/rp/stage/:sessionId/branch
      if (req.method == 'POST' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'stage' &&
          parts[4] == 'branch') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final sid = int.parse(parts[3]);
        final forkTurnId = (body['forkTurnId'] as num?)?.toInt() ?? 1;
        final title = (body['title'] as String? ?? '剧情分支').trim();
        final branchId = s.forkRpBranch(
          parentSessionId: sid,
          forkTurnId: forkTurnId,
          title: title.isEmpty ? '剧情分支' : title,
        );
        await _sendJson(req, {
          'ok': true,
          'branchSessionId': branchId,
          'state': _buildState(),
        });
        return;
      }

      // POST /api/rp/sessions
      if (req.method == 'POST' && path == '/api/rp/sessions') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final charId = (body['characterId'] as num?)?.toInt();
        if (charId == null) {
          await _sendJson(req, {'error': 'missing_characterId'}, status: 400);
          return;
        }
        final sid = s.startRpSession(
          characterId: charId,
          worldbookId: (body['worldbookId'] as num?)?.toInt(),
          presetId: (body['presetId'] as num?)?.toInt(),
          personaId: (body['personaId'] as num?)?.toInt(),
          partnerId: (body['partnerId'] as num?)?.toInt(),
        );
        await _sendJson(req, {'sessionId': sid, 'state': _buildState()});
        return;
      }

      // GET /api/rp/stage/:sessionId
      if (req.method == 'GET' &&
          parts.length == 4 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'stage') {
        final sid = int.parse(parts[3]);
        if (!store.isRpSession(sid)) {
          await _sendJson(req, {'error': 'not_rp_session'}, status: 404);
          return;
        }
        final ctrl = RpSessionStageController(
          store: store,
          sessionId: sid,
          inspectSnapshot: _rpInspectCache[sid],
        );
        final b = ctrl.binding();
        final snap = ctrl.latestInspect();
        final rb = store.rpBinding(sid);
        await _sendJson(req, {
          'binding': {
            'sessionId': b.sessionId,
            'characterId': rb?['character_id'],
            'characterName': b.characterName,
            'worldbookId': rb?['worldbook_id'],
            'worldbookName': b.worldbookName,
            'presetId': rb?['preset_id'],
            'presetName': b.presetName,
            'personaId': rb?['persona_id'],
            'personaName': b.personaName,
            'pinMode': b.pinMode.name,
            'allowSharedMemory': b.allowSharedMemory,
            'allowTools': b.allowTools,
          },
          'hudMetrics': [
            for (final m in ctrl.hudMetrics())
              {
                'key': m.key,
                'label': m.label,
                'displayValue': m.displayValue,
                'kind': m.kind.name,
                'ratio': m.ratio,
              },
          ],
          'checkpoints': [
            for (final cp in ctrl.checkpoints())
              {
                'snapshotId': cp.snapshotId,
                'turnId': cp.turnId,
                'label': cp.label,
                'diffSummary': cp.diffSummary,
                'createdAt': cp.createdAt.millisecondsSinceEpoch,
              },
          ],
          if (snap != null)
            'inspect': {
              'totalEstimatedTokens': snap.totalEstimatedTokens,
              'tokenBudget': snap.tokenBudget,
              'degradedParams': snap.degradedParams,
              'segments': [
                for (final s in snap.segments)
                  {'label': s.label, 'tokens': s.tokens, 'preview': s.preview},
              ],
              'worldbookTrace': [
                for (final t in snap.worldbookTrace)
                  {
                    'entryId': t.entryId,
                    'title': t.title,
                    'hit': t.hit,
                    'reason': t.reason,
                    'tokenCost': t.tokenCost,
                  },
              ],
            },
        });
        return;
      }

      // POST /api/rp/stage/:sessionId/rollback
      if (req.method == 'POST' &&
          parts.length == 5 &&
          parts[0] == 'api' &&
          parts[1] == 'rp' &&
          parts[2] == 'stage' &&
          parts[4] == 'rollback') {
        final bound = await _readBoundJson(req);
        if (bound == null) return;
        final s = bound.binding.store;
        final body = bound.body;
        final sid = int.parse(parts[3]);
        final snapId = (body['snapshotId'] as num?)?.toInt();
        if (snapId == null) {
          await _sendJson(req, {'error': 'missing_snapshotId'}, status: 400);
          return;
        }
        s.rollbackRpCheckpoint(sid, snapId);
        await _sendJson(req, {'ok': true});
        return;
      }

      // POST /api/shutdown
      if (req.method == 'POST' && path == '/api/shutdown') {
        await _sendJson(req, {'ok': true});
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 80), () async {
            await close();
            if (onShutdown != null) {
              await onShutdown!();
            } else {
              store.close();
              exit(0);
            }
          }),
        );
        return;
      }

      await _sendJson(req, {'error': 'not_found'}, status: HttpStatus.notFound);
    } on _AccountLockedException {
      await _sendJson(req, {
        'error': 'account_locked',
        'locked': true,
      }, status: 423);
    } on _PayloadTooLargeException catch (e) {
      await _sendJson(req, {
        'error': '请求体积超过限制（${e.maxBytes ~/ (1024 * 1024)} MB）。',
      }, status: HttpStatus.requestEntityTooLarge);
    } on ArgumentError catch (e) {
      await _sendJson(req, {
        'error': e.message.toString(),
      }, status: HttpStatus.badRequest);
    } on ChatProblem catch (e) {
      await _sendJson(req, {'error': e.message}, status: HttpStatus.badRequest);
    } on FormatException catch (e) {
      await _sendJson(req, {'error': e.message}, status: HttpStatus.badRequest);
    } catch (e) {
      await _sendJson(req, {
        'error': e.toString(),
      }, status: HttpStatus.internalServerError);
    } finally {
      if (trackedMutation) {
        _inFlightMutations--;
        if (_inFlightMutations <= 0) {
          _inFlightMutations = 0;
          final c = _mutationsDrained;
          _mutationsDrained = null;
          if (c != null && !c.isCompleted) c.complete();
        }
      }
    }
  }

  Future<void> _serveFile(HttpRequest req, File file) async {
    if (!file.existsSync()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final ext = p.extension(file.path).toLowerCase();
    final mime = switch (ext) {
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.mp4' => 'video/mp4',
      '.webm' => 'video/webm',
      _ => 'application/octet-stream',
    };
    _cors(req, req.response);
    req.response.headers.set(HttpHeaders.contentTypeHeader, mime);
    await req.response.addStream(file.openRead());
    await req.response.close();
  }

  Future<void> _handleChatStream(
    HttpRequest req, {
    bool regenerate = false,
  }) async {
    final binding = _captureBinding();
    final activeStore = binding.store;
    final body = await _readJson(req);
    if (!_isBindingValid(binding)) {
      await _sendJson(req, {'error': 'account_changed'}, status: 409);
      return;
    }
    final pid = (body['partnerId'] as num?)?.toInt();
    final sid = (body['sessionId'] as num?)?.toInt();
    final assistantMsgId = (body['messageId'] as num?)?.toInt();
    final input = (body['input'] as String? ?? '').trim();
    final quotedText = (body['quotedText'] as String?)?.trim();
    final safeQuote = (quotedText != null && quotedText.isNotEmpty)
        ? quotedText
        : null;
    if (pid == null ||
        sid == null ||
        (!regenerate && input.isEmpty) ||
        (regenerate && assistantMsgId == null)) {
      await _sendJson(req, {'error': 'missing_params'}, status: 400);
      return;
    }
    final partner = activeStore.partner(pid);
    if (partner == null) {
      await _sendJson(req, {'error': 'partner_not_found'}, status: 404);
      return;
    }
    final modelId = partner['model_id'] as int?;
    final model = modelId == null ? null : activeStore.model(modelId);
    if (model == null) {
      await _sendJson(req, {
        'error': '请先为该伙伴选择可用的聊天模型',
      }, status: HttpStatus.badRequest);
      return;
    }
    final secretRef = model['secret_ref'] as String;
    final secret =
        await vault.read(key: activeStore.dataRoot.secretKey(secretRef)) ?? '';
    if (!_isBindingValid(binding)) {
      await _sendJson(req, {'error': 'account_changed'}, status: 409);
      return;
    }
    if (!activeStore.ownsSession(pid, sid)) {
      await _sendJson(req, {'error': '会话不存在。'}, status: 404);
      return;
    }
    if (_activeStreams.containsKey(sid)) {
      await _sendJson(req, {'error': '会话正在回复，请先停止。'}, status: 409);
      return;
    }
    final target = Uri.parse(model['base'] as String);
    if (secret.isEmpty && target.scheme == 'https') {
      await _sendJson(req, {
        'error': '未找到 API 密钥，请在系统设置中重新配置',
      }, status: HttpStatus.badRequest);
      return;
    }

    final analysisRev = activeStore.analysisRevision(pid);
    final Turn turn;
    try {
      turn = regenerate
          ? activeStore.revisionTurn(pid, sid, assistantMsgId!)
          : activeStore.beginTurn(pid, sid, input);
    } on StateError catch (e) {
      await _sendJson(req, {'error': e.message}, status: HttpStatus.badRequest);
      return;
    }
    late final bool isRp;
    late final String turnInput;
    late final List<PromptMessage> messages;
    Map<String, Object?>? safeParams;
    try {
      turnInput = regenerate
          ? activeStore.userText(pid, sid, turn.userId)
          : input;
      final historyPairs = activeStore.history(pid, sid, turn.userId);
      isRp = activeStore.isRpSession(sid);
      final window = (model['window'] as int? ?? 8192).clamp(2048, 128000);
      if (isRp) {
        final ctx = activeStore.resolveRpContext(sid);
        final b = activeStore.rpBinding(sid);
        final schema = activeStore.rpVarSchemas(b?['character_id'] as int?);
        final shared = ctx.allowSharedMemory
            ? activeStore.sharedMemoriesForPartner(pid)
            : const <Record>[];
        final rpBuilt = assembleRpPrompt(
          character: ctx.character,
          worldbookEntries: ctx.entries,
          scanDepth: (ctx.worldbook?['scan_depth'] as int?) ?? 6,
          worldbookBudget: (ctx.worldbook?['token_budget'] as int?) ?? 1500,
          preset: ctx.preset,
          personaRow: ctx.persona,
          input: safeQuote == null
              ? turnInput
              : '引用资料（JSON）\n${jsonEncode({'body': safeQuote})}\n本轮输入\n$turnInput',
          history: historyPairs,
          window: window,
          varSchema: schema,
          varState: activeStore.rpVarState(sid),
          sharedMemories: shared,
          storySummaries: activeStore.rpStorySummaries(sid),
          allowSharedMemory: ctx.allowSharedMemory,
        );
        _rpInspectCache[sid] = rpBuilt.inspect;
        messages = rpBuilt.messages;
        safeParams = rpBuilt.safeParams;
      } else {
        final assembled = assemblePrompt(
          profile: persona(partner),
          input: turnInput,
          history: historyPairs,
          memories: activeStore.recallMemories(pid),
          window: window,
          quote: safeQuote == null ? null : jsonEncode({'body': safeQuote}),
          now: DateTime.now(),
        );
        messages = assembled.messages;
      }
    } catch (e) {
      final msg = e is ChatProblem
          ? e.message
          : (e is StateError ? e.message : e.toString());
      if (!regenerate) {
        try {
          activeStore.finish(
            pid,
            turn,
            '',
            'failed',
            error: msg,
            ordinaryModel: modelId,
          );
        } catch (_) {}
      }
      await _sendJson(req, {'error': msg}, status: HttpStatus.badRequest);
      return;
    }

    final res = req.response;
    res.bufferOutput = false;
    res.statusCode = HttpStatus.ok;
    _cors(req, res);
    res.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
    res.headers.set('Cache-Control', 'no-cache');
    res.headers.set('Connection', 'keep-alive');

    var emitChain = Future<void>.value();
    Future<void> emit(String event, Map<String, dynamic> data) {
      final line = 'event: $event\ndata: ${jsonEncode(data)}\n\n';
      emitChain = emitChain.then((_) async {
        try {
          res.write(line);
          await res.flush();
        } catch (_) {}
      });
      return emitChain;
    }

    final rawBuf = StringBuffer();
    final visibleBuf = StringBuffer();
    final replyFilter = ReplyText();
    final sw = Stopwatch()..start();
    final completer = Completer<void>();
    final streamCancel = Completer<void>();
    var finalized = false;
    var usedAgentTools = false;
    StreamSubscription<String>? sub;
    late final _ActiveStreamHandle handle;

    Future<void> finalizeStream(
      String finalState, {
      String? errorMsg,
      bool allowDetachingStoreCancel = false,
      bool fromDone = false,
    }) async {
      if (finalized) return;
      finalized = true;
      if (!streamCancel.isCompleted) streamCancel.complete();
      _cancelPendingApprovals(sessionId: sid);
      if (!fromDone) {
        try {
          await sub?.cancel();
        } catch (_) {}
      }
      final tail = replyFilter.finish();
      if (tail.isNotEmpty) {
        visibleBuf.write(tail);
        if (finalState == 'complete' && _isBindingValid(binding)) {
          await emit('delta', {'text': tail});
        }
      }
      final rawText = rawBuf.toString();
      final visibleText = visibleBuf.toString();
      var effectiveState = finalState;
      var effectiveError = errorMsg;
      String? contactNotice;
      final canWriteComplete = _isBindingValid(binding);
      final canWriteCancel =
          finalState != 'complete' &&
          (canWriteComplete || allowDetachingStoreCancel);
      if (canWriteComplete || canWriteCancel) {
        try {
          if (regenerate) {
            if (canWriteComplete &&
                finalState == 'complete' &&
                visibleText.trim().isNotEmpty) {
              activeStore.revise(pid, turn, body: rawText, model: modelId);
            }
          } else {
            activeStore.finish(
              pid,
              turn,
              rawText,
              finalState,
              error: errorMsg,
              ordinaryModel: usedAgentTools ? null : modelId,
            );
            if (canWriteComplete && finalState == 'complete') {
              if (isRp) {
                final turnRow = activeStore
                    .messages(pid, sid, limit: 10)
                    .where((m) => m['id'] == turn.assistantId)
                    .firstOrNull;
                final turnId =
                    (turnRow?['turn_id'] as int?) ?? turn.assistantId;
                activeStore.applyRpTurnVariables(
                  sessionId: sid,
                  turnId: turnId,
                  rawReply: rawText,
                );
                activeStore.maybeCompressRpSummary(sid);
              } else {
                try {
                  contactNotice = runOrdinaryTurnSyncHooks(
                    store: activeStore,
                    partnerId: pid,
                    turn: turn,
                    userInput: turnInput,
                    allowProactiveSuggestion: true,
                  );
                  if (contactNotice != null) _proactiveScheduler.sync();
                } catch (_) {}
                unawaited(
                  runSemanticMemoryLearning(
                    store: activeStore,
                    partnerId: pid,
                    turn: turn,
                    userInput: turnInput,
                    modelId: modelId,
                    expectedRevision: analysisRev,
                    vault: vault,
                    client: client,
                    isStillValid: () => _isBindingValid(binding),
                  ),
                );
              }
            }
          }
        } catch (e) {
          effectiveState = 'failed';
          effectiveError = regenerate ? '无法保存新版本，已保留原回复：$e' : '本地保存失败：$e';
        }
      }
      if (effectiveState == 'failed') {
        await emit('error', {'message': effectiveError ?? '模型返回错误'});
      }
      await emit('done', {
        'state': effectiveState,
        'body': visibleText,
        'assistantId': turn.assistantId,
        'hasTools': usedAgentTools,
        'error': ?effectiveError,
        'notice': ?contactNotice,
      });
      if (identical(_activeStreams[sid], handle)) {
        _activeStreams.remove(sid);
      }
      if (!completer.isCompleted) completer.complete();
    }

    handle = _ActiveStreamHandle(
      (String state, {bool allowDetachingStoreCancel = false}) =>
          finalizeStream(
            state,
            allowDetachingStoreCancel: allowDetachingStoreCancel,
          ),
    );
    _activeStreams[sid] = handle;
    unawaited(
      emit('turn', {'userId': turn.userId, 'assistantId': turn.assistantId}),
    );

    // If client disconnects mid-stream, finalize idempotently as cancelled.
    unawaited(
      res.done
          .then((_) {
            if (!finalized) unawaited(finalizeStream('cancelled'));
          })
          .catchError((_) {
            if (!finalized) unawaited(finalizeStream('cancelled'));
          }),
    );

    // Regenerate is strictly text-only: never attach AgentTools or replay side effects.
    final agentTask = regenerate
        ? null
        : AgentTools.build(
            store: activeStore,
            partnerId: pid,
            isRp: isRp,
            assistantMessageId: turn.assistantId,
            isValid: () => !finalized && _isBindingValid(binding),
            cancelFuture: streamCancel.future,
            nowProvider: nowProvider,
            onEvent: (ev) {
              if (finalized || !_isBindingValid(binding)) return;
              final title = agentToolTitles[ev.name] ?? ev.name;
              if (ev.kind == 'start') {
                usedAgentTools = true;
                unawaited(
                  emit('tool_start', {
                    'callId': ev.callId,
                    'name': ev.name,
                    'title': title,
                    'args': ev.arguments ?? const <String, dynamic>{},
                  }),
                );
              } else {
                final out = ev.output ?? '';
                unawaited(
                  emit('tool_result', {
                    'callId': ev.callId,
                    'name': ev.name,
                    'title': title,
                    'ok': ev.ok,
                    'preview': out.length > 600
                        ? '${out.substring(0, 600)}…'
                        : out,
                  }),
                );
              }
            },
            onApproval: (approvalReq) async {
              if (finalized || !_isBindingValid(binding)) {
                return AgentApprovalOutcome.cancelled;
              }
              final approvalId =
                  'apr_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(999999)}';
              final decision = Completer<AgentApprovalOutcome>();
              final waitDuration = approvalReq.expiresAt.difference(
                DateTime.now(),
              );
              final timer = Timer(
                waitDuration.isNegative ? Duration.zero : waitDuration,
                () {
                  _pendingApprovals.remove(approvalId);
                  if (!decision.isCompleted) {
                    decision.complete(AgentApprovalOutcome.expired);
                  }
                },
              );
              _pendingApprovals[approvalId] = _PendingToolApproval(
                completer: decision,
                binding: binding,
                sessionId: sid,
                partnerId: pid,
                timer: timer,
              );
              await emit('tool_approval', {
                'approvalId': approvalId,
                'runId': approvalReq.runId,
                'partnerId': approvalReq.partnerId,
                'partnerName': approvalReq.partnerName,
                'toolName': approvalReq.toolName,
                'toolTitle': approvalReq.toolTitle,
                'riskLevel': approvalReq.riskLevel,
                'summary': approvalReq.summary,
                'detail': approvalReq.detail,
                'detailLength': approvalReq.detail.length,
                'expiresAt': approvalReq.expiresAt.millisecondsSinceEpoch,
              });
              try {
                return await Future.any<AgentApprovalOutcome>([
                  decision.future,
                  streamCancel.future.then(
                    (_) => AgentApprovalOutcome.cancelled,
                  ),
                ]);
              } finally {
                _pendingApprovals.remove(approvalId);
                timer.cancel();
              }
            },
          );

    final clientRef = client;
    sub =
        (clientRef is OpenAiClient
                ? clientRef.stream(
                    base: model['base'] as String,
                    model: model['model'] as String,
                    secret: secret,
                    messages: messages,
                    task: agentTask,
                    extraParams: safeParams,
                    preserveStatePatch: isRp,
                  )
                : clientRef.stream(
                    base: model['base'] as String,
                    model: model['model'] as String,
                    secret: secret,
                    messages: messages,
                  ))
            .listen(
              (chunk) {
                if (finalized) return;
                if (!_isBindingValid(binding)) {
                  unawaited(finalizeStream('cancelled'));
                  return;
                }
                rawBuf.write(chunk);
                final visible = replyFilter.add(chunk);
                if (visible.isNotEmpty) {
                  visibleBuf.write(visible);
                  unawaited(emit('delta', {'text': visible}));
                }
                if (!regenerate && sw.elapsedMilliseconds >= 320) {
                  sw.reset();
                  try {
                    activeStore.checkpoint(pid, turn, visibleBuf.toString());
                  } catch (_) {}
                }
              },
              onError: (Object err) {
                final msg = err is ChatProblem ? err.message : err.toString();
                unawaited(
                  finalizeStream('failed', errorMsg: msg, fromDone: true),
                );
              },
              onDone: () {
                unawaited(finalizeStream('complete', fromDone: true));
              },
              cancelOnError: true,
            );

    await completer.future;
    try {
      await res.close();
    } catch (_) {}
  }

  Uint8List? _decodeBase64Image(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final b64 = raw.contains(',') ? raw.split(',').last : raw;
    try {
      return base64Decode(b64);
    } catch (_) {
      return null;
    }
  }

  String _defaultAvatarUrl(String name, String? customFile) {
    if (customFile != null && customFile.isNotEmpty) {
      return 'http://127.0.0.1:$port/api/avatars/${Uri.encodeComponent(customFile)}?token=$token';
    }
    final lower = name.toLowerCase();
    if (lower.contains('芙宁娜') || lower.contains('furina')) {
      return 'media/chibi/furina_art.jpg';
    }
    if (lower.contains('绫华') || lower.contains('ayaka')) {
      return 'media/chibi/ayaka_art.jpg';
    }
    if (lower.contains('胡桃') || lower.contains('hutao')) {
      return 'media/chibi/hutao_art.jpg';
    }
    return '';
  }

  Map<String, dynamic> _uiPrefsJson() => {
    'palette': themeController.paletteId.name,
    'wallpaperId': themeController.wallpaperId,
    'customWallpaperPath': themeController.customWallpaperPath,
    'wallpaperFit': themeController.wallpaperFit,
    'wallpaperMotion': themeController.wallpaperMotion,
    'veilStrength': themeController.veilStrength,
    'enabledFx': themeController.enabledFx.toList(),
    'fxIntensity': themeController.fxIntensity,
    'showDeskPet': themeController.showDeskPet,
    'partnerChibis': {
      for (final p in store.partners())
        '${p['id']}': ?themeController.partnerChibi(p['id'] as int),
    },
  };

  Map<String, dynamic> _buildState() {
    final providers = store.providers();
    final allModels = <Map<String, dynamic>>[];
    for (final prov in providers) {
      final provId = prov['id'] as int;
      final provEnabled = prov['enabled'] == 1;
      for (final m in store.catalog(provId)) {
        if (provEnabled && m['enabled'] == 1) {
          allModels.add({
            'id': m['id'],
            'providerId': provId,
            'providerName': prov['name'],
            'model': m['model'],
            'label': "${prov['name']} · ${m['model']}",
          });
        }
      }
    }

    final partnersJson = <Map<String, dynamic>>[];
    final rpIds = store.rpSessionIds();
    for (final row in store.partners()) {
      final pid = row['id'] as int;
      final modelId = row['model_id'] as int?;
      final modelRow = modelId == null ? null : store.model(modelId);
      final sessions = store.sessions(pid);
      final allMem = store.memoriesWithSources(pid);
      final mode = store.tools.mode(pid);
      final blocked = store.tools.blocked(pid);
      final allCaps = Capability.values.map((c) => c.name).toSet();
      final isChatOnly = allCaps.every(blocked.contains);
      partnersJson.add({
        'id': pid,
        'name': row['name'],
        'description': personaDescription(persona(row)),
        'avatarUrl': _defaultAvatarUrl(
          row['name'] as String,
          row['avatar'] as String?,
        ),
        'hasCustomAvatar': row['avatar'] != null,
        'modelId': modelId,
        'modelLabel': modelRow == null
            ? '选择模型'
            : "${modelRow['name']} · ${modelRow['model']}",
        'chatOnly': isChatOnly,
        'permissionMode': mode.name,
        'permissionTitle': isChatOnly ? '仅聊天' : mode.title,
        'blockedCapabilities': blocked.toList(),
        'memoryIsolated': row['memory_isolated'] == 1,
        'recentText': row['recent_text'] ?? '暂无对话',
        'sessions': [
          for (final s in sessions)
            {
              'id': s['id'],
              'title': s['title'] ?? '新会话',
              'lastActivity': s['last_activity'],
              'isRp': rpIds.contains(s['id']),
            },
        ],
        'memories': [
          for (final m in allMem)
            {
              'id': m['id'],
              'type': m['type'],
              'label': m['label'] ?? '',
              'body': m['body'],
              'confirmed': m['state'] == 'confirmed',
              'pinned': m['pinned'] == 1,
              'eventDay': m['event_day'],
              'validUntil': m['valid_until'],
              'sourceMessageId': m['source_message_id'],
              'sourceSessionId': m['source_session_id'],
            },
        ],
      });
    }

    return {
      'app': '星澜 · Astralis',
      'toolsEnabled': store.tools.enabled,
      'toolCapabilities': {
        for (final c in Capability.values) c.name: store.tools.allowed(c),
      },
      'partners': partnersJson,
      'models': allModels,
      'providers': [
        for (final prov in providers)
          {
            'id': prov['id'],
            'name': prov['name'],
            'base': prov['base'],
            'enabled': prov['enabled'] == 1,
            'activeModels': prov['active'] ?? 0,
            'totalModels': prov['total'] ?? 0,
          },
      ],
      'uiPrefs': _uiPrefsJson(),
    };
  }

  Map<String, dynamic> _profileToJson(ProfileSummary p) => {
    'id': p.id,
    'displayName': p.displayName,
    'hasPin': p.hasPin,
    'lastUsedAt': p.lastUsedAt.millisecondsSinceEpoch,
    'isActive': p.isActive,
  };

  Future<Map<String, dynamic>> _buildAccountsPayload() async {
    final mgr = accounts;
    if (mgr == null) {
      return {
        'enabled': false,
        'locked': false,
        'isPortableMode': store.dataRoot.isPortable,
        'dataRootPath': store.dataRoot.rootDir.path,
        'manualReleasesUrl': kDefaultManualReleasesUrl,
        'profiles': const [],
        'activeId': null,
        'legacyPending': false,
        'legacyProbe': null,
      };
    }
    final profiles = mgr.listProfiles();
    final active = profiles.where((p) => p.isActive).firstOrNull;
    final locked = mgr.store == null;
    final legacyExists =
        !mgr.isPortableMode &&
        mgr.legacy?.dbFile.existsSync() == true &&
        !mgr.legacyImported;
    final dismissed = mgr.store?.preference('migration_seen') == true;
    LegacyProbeResult? probe;
    if (legacyExists && legacyImporter != null) {
      try {
        probe = await legacyImporter!.probeLegacyData();
      } catch (_) {}
    }
    return {
      'enabled': true,
      'locked': locked,
      'isPortableMode': mgr.isPortableMode,
      'dataRootPath': mgr.dataRootDisplayPath,
      'manualReleasesUrl': mgr.manualReleasesUrl,
      'profiles': [for (final pr in profiles) _profileToJson(pr)],
      'activeId': active?.id,
      'legacyPending': legacyExists && !dismissed && (probe?.detected == true),
      'legacyProbe': probe == null || !probe.detected
          ? null
          : {
              'detected': true,
              'legacyPath': probe.legacyPath,
              'schemaVersion': probe.schemaVersion,
              'partnerCount': probe.partnerCount,
              'sessionCount': probe.sessionCount,
              'messageCount': probe.messageCount,
              'memoryCount': probe.memoryCount,
              'providerCount': probe.providerCount,
            },
    };
  }

  Map<String, dynamic> _updateStateJsonWithMeta(LocalUpdateService svc) => {
    ..._updateStateToJson(svc.currentState()),
    'configured': svc.isConfigured,
    'manifestSource': svc.manifestSource,
    'betaChannelEnabled': svc.betaChannelEnabled,
    'lastCheckedAt': svc.lastCheckedAt?.toUtc().toIso8601String(),
    'remindedVersion': svc.remindedVersion,
    'remindedUntilUtc': svc.remindedUntilUtc?.toUtc().toIso8601String(),
    'reminderActive': svc.reminderActive,
    'manualReleasesUrl':
        accounts?.manualReleasesUrl ?? kDefaultManualReleasesUrl,
  };

  Map<String, dynamic> _updateStateToJson(UpdateUiState u) => {
    'currentVersion': u.currentVersion,
    'channel': u.channel.name,
    'phase': u.phase.name,
    'downloadProgress': u.downloadProgress,
    'errorMessage': u.errorMessage,
    'manifest': u.manifest == null
        ? null
        : {
            'channel': u.manifest!.channel.name,
            'version': u.manifest!.version,
            'buildNumber': u.manifest!.buildNumber,
            'publishedAt': u.manifest!.publishedAt.toIso8601String(),
            'minAppVersion': u.manifest!.minAppVersion,
            'schemaVersion': u.manifest!.schemaVersion,
            'sizeBytes': u.manifest!.sizeBytes,
            'sha256': u.manifest!.sha256,
            'notesMarkdown': u.manifest!.notesMarkdown,
            'signatureVerified': u.manifest!.signatureVerified,
          },
    'rollbackConflict': u.rollbackConflict == null
        ? null
        : {
            'currentAppMaxSchema': u.rollbackConflict!.currentAppMaxSchema,
            'detectedDbSchema': u.rollbackConflict!.detectedDbSchema,
            'newerMessagesCount': u.rollbackConflict!.newerMessagesCount,
            'newerMemoriesCount': u.rollbackConflict!.newerMemoriesCount,
            'preservedNewDbCopyPath':
                u.rollbackConflict!.preservedNewDbCopyPath,
            'preUpdateSnapshotPath': u.rollbackConflict!.preUpdateSnapshotPath,
          },
  };
}

class _AccountLockedException implements Exception {
  const _AccountLockedException();
}

class _PayloadTooLargeException implements Exception {
  const _PayloadTooLargeException(this.maxBytes);
  final int maxBytes;
}

class _ReqBinding {
  const _ReqBinding({
    required this.epoch,
    required this.profileId,
    required this.store,
  });
  final int epoch;
  final String? profileId;
  final Store store;
}

class _ActiveStreamHandle {
  const _ActiveStreamHandle(this.finalize);
  final Future<void> Function(
    String finalState, {
    bool allowDetachingStoreCancel,
  })
  finalize;
}

class _PendingToolApproval {
  const _PendingToolApproval({
    required this.completer,
    required this.binding,
    required this.sessionId,
    required this.partnerId,
    required this.timer,
  });
  final Completer<AgentApprovalOutcome> completer;
  final _ReqBinding binding;
  final int sessionId;
  final int partnerId;
  final Timer timer;
}

class _ExportGrant {
  const _ExportGrant({
    required this.file,
    required this.fileName,
    required this.profileId,
    required this.epoch,
    required this.expiresAt,
  });
  final File file;
  final String fileName;
  final String? profileId;
  final int epoch;
  final DateTime expiresAt;
}

class _StagedPreview {
  const _StagedPreview({
    required this.preview,
    required this.stagedFile,
    required this.profileId,
    required this.epoch,
    required this.expiresAt,
  });
  final BackupDryRunPreview preview;
  final File stagedFile;
  final String? profileId;
  final int epoch;
  final DateTime expiresAt;
}
