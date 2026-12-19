import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'contracts/m4_updater_contract.dart';
import 'data_root.dart';
import 'store.dart';

/// Current compiled app version metadata (kept in sync with `pubspec.yaml`).
const kCurrentAppVersion = '0.11.0';
const kCurrentBuildNumber = 30;

/// Embedded read-only Ed25519 public key (base64, 32 raw bytes).
/// Production builds inject the release signing public key via
/// `--dart-define=ASTRALIS_UPDATE_PUBKEY=<base64>`.
const kDefaultUpdatePublicKeyBase64 = String.fromEnvironment(
  'ASTRALIS_UPDATE_PUBKEY',
  defaultValue: '',
);

/// Embedded update manifest URL (empty by default until configured at build).
const kDefaultUpdateManifestUrl = String.fromEnvironment(
  'ASTRALIS_UPDATE_MANIFEST_URL',
  defaultValue: '',
);

/// Canonical JSON payload covered by `signature_ed25519`.
String canonicalManifestPayload(Map<String, Object?> manifest) => jsonEncode({
  'channel': manifest['channel'],
  'version': manifest['version'],
  'build': manifest['build'],
  'published_at': manifest['published_at'],
  'min_app_version': manifest['min_app_version'],
  'schema_version': manifest['schema_version'],
  'package_url': manifest['package_url'],
  'sha256': manifest['sha256'],
  'size_bytes': manifest['size_bytes'],
  'notes_md': manifest['notes_md'],
});

/// Strictly compares `candidateVersion+candidateBuild` against current.
bool isStrictlyNewerVersion({
  required String candidateVersion,
  required int candidateBuild,
  required String currentVersion,
  required int currentBuild,
}) {
  final cmp = _compareSemver(candidateVersion, currentVersion);
  if (cmp != 0) return cmp > 0;
  return candidateBuild > currentBuild;
}

bool meetsMinVersion({
  required String minAppVersion,
  required String currentVersion,
}) => _compareSemver(currentVersion, minAppVersion) >= 0;

int _compareSemver(String a, String b) {
  List<int> parse(String v) => v
      .split('+')[0]
      .split('-')[0]
      .split('.')
      .map((s) => int.tryParse(s.trim()) ?? 0)
      .toList();
  final pa = parse(a);
  final pb = parse(b);
  for (var i = 0; i < 3; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// Verifies an Ed25519 signature over [canonicalManifestPayload].
Future<VerifiedUpdateManifest> verifySignedManifest(
  Map<String, Object?> rawManifest, {
  required String publicKeyBase64,
}) async {
  final sigB64 = rawManifest['signature_ed25519'] as String?;
  if (sigB64 == null || sigB64.isEmpty) {
    throw const FormatException('更新清单缺少 Ed25519 签名。');
  }
  if (publicKeyBase64.trim().isEmpty) {
    throw const FormatException('未配置更新验签公钥，已拒绝安装。');
  }
  final pubBytes = base64Decode(publicKeyBase64.trim());
  final sigBytes = base64Decode(sigB64.trim());
  final payload = utf8.encode(canonicalManifestPayload(rawManifest));
  final algo = Ed25519();
  final ok = await algo.verify(
    payload,
    signature: Signature(
      sigBytes,
      publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
    ),
  );
  if (!ok) {
    throw const FormatException('更新清单 Ed25519 签名校验失败，可能已被篡改。');
  }
  final channelStr = (rawManifest['channel'] as String? ?? 'stable').toLowerCase();
  return VerifiedUpdateManifest(
    channel: channelStr == 'beta' ? UpdateChannel.beta : UpdateChannel.stable,
    version: rawManifest['version'] as String,
    buildNumber: (rawManifest['build'] as num).toInt(),
    publishedAt: DateTime.parse(rawManifest['published_at'] as String),
    minAppVersion: rawManifest['min_app_version'] as String? ?? '0.11.0',
    schemaVersion: (rawManifest['schema_version'] as num).toInt(),
    sizeBytes: (rawManifest['size_bytes'] as num).toInt(),
    sha256: (rawManifest['sha256'] as String).toLowerCase(),
    notesMarkdown: rawManifest['notes_md'] as String? ?? '',
    signatureVerified: true,
  );
}

/// Resumable HTTP downloader supporting `Range: bytes=<offset>-` and strict
/// exact `size_bytes` + SHA-256 verification. Deletes temp files on any failure.
Future<File> downloadAndVerifyPackage({
  required Uri url,
  required File targetFile,
  required int expectedSize,
  required String expectedSha256,
  void Function(double progress)? onProgress,
  int maxAttempts = 4,
}) async {
  final partFile = File('${targetFile.path}.part');
  targetFile.parent.createSync(recursive: true);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    var attempt = 0;
    while (true) {
      attempt++;
      final existing = partFile.existsSync() ? partFile.lengthSync() : 0;
      if (existing > expectedSize) {
        partFile.deleteSync();
      }
      final offset = partFile.existsSync() ? partFile.lengthSync() : 0;
      try {
        final req = await client.getUrl(url);
        req.followRedirects = true;
        if (offset > 0) {
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
        }
        final res = await req.close();
        final resuming = res.statusCode == HttpStatus.partialContent && offset > 0;
        if (!resuming && res.statusCode != HttpStatus.ok) {
          throw HttpException('下载失败（HTTP ${res.statusCode}）', uri: url);
        }
        final sink = partFile.openWrite(
          mode: resuming ? FileMode.append : FileMode.write,
        );
        var written = resuming ? offset : 0;
        try {
          await for (final chunk in res) {
            sink.add(chunk);
            written += chunk.length;
            if (expectedSize > 0) {
              onProgress?.call((written / expectedSize).clamp(0.0, 1.0));
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (partFile.lengthSync() < expectedSize && attempt < maxAttempts) {
          continue; // server dropped early; resume via Range
        }
        break;
      } catch (e) {
        if (attempt >= maxAttempts) {
          if (partFile.existsSync()) partFile.deleteSync();
          rethrow;
        }
      }
    }

    final actualSize = partFile.lengthSync();
    if (actualSize != expectedSize) {
      partFile.deleteSync();
      throw FormatException('安装包大小不匹配：期望 $expectedSize，实际 $actualSize。');
    }
    final digest = (await crypto.sha256.bind(partFile.openRead()).first)
        .toString()
        .toLowerCase();
    if (digest != expectedSha256.toLowerCase()) {
      partFile.deleteSync();
      throw FormatException('安装包 SHA-256 校验失败，已自动清理临时文件。');
    }
    if (targetFile.existsSync()) targetFile.deleteSync();
    return partFile.renameSync(targetFile.path);
  } finally {
    client.close(force: true);
  }
}

/// Detects cross-schema rollback conflict and preserves a WAL-consistent,
/// integrity-verified copy of the newer database before surfacing
/// [RollbackDbConflict] to the user.
///
/// NEVER restores the snapshot or overwrites the newer DB automatically.
RollbackDbConflict? detectRollbackDbConflict(
  DataRoot root, {
  required int currentAppMaxSchema,
}) {
  if (!root.dbFile.existsSync()) return null;
  int detectedSchema;
  int newMsgCount = 0;
  int newMemCount = 0;
  root.backupsDir.createSync(recursive: true);
  final ts = DateTime.now().microsecondsSinceEpoch;
  File? preservedFile;
  final roDb = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
  try {
    detectedSchema =
        roDb.select('PRAGMA user_version').single.values.single as int;
    if (detectedSchema <= currentAppMaxSchema) return null;
    newMsgCount = _safeCount(roDb, 'messages');
    newMemCount = _safeCount(roDb, 'memories');
    final target = File(
      p.join(root.backupsDir.path, 'preserved-newer-v$detectedSchema-$ts.sqlite3'),
    );
    try {
      roDb.execute(
        "VACUUM INTO '${target.path.replaceAll("'", "''")}'",
      );
      preservedFile = target;
    } catch (e) {
      try {
        if (target.existsSync()) target.deleteSync();
      } catch (_) {}
      throw StateError('无法生成 WAL 一致性数据库快照（VACUUM INTO 失败）：$e。已中止回退恢复以保护数据完整。');
    }
  } finally {
    roDb.close();
  }
  final preserved = preservedFile;
  if (!_verifyDbIntegrity(preserved, expectedMinSchema: detectedSchema)) {
    throw StateError('保留的新版本数据库副本未通过完整性校验，已中止自动回退检测。');
  }

  // Locate latest pre-update snapshot compatible with currentAppMaxSchema and passing integrity_check.
  File? bestSnapshot;
  var snapMsgCount = 0;
  var snapMemCount = 0;
  final snaps = root.backupsDir
      .listSync()
      .whereType<File>()
      .where((f) {
        final name = p.basename(f.path);
        return name.startsWith('pre-update-') || name.startsWith('companion-v');
      })
      .toList()
    ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));

  for (final f in snaps) {
    try {
      final db = sqlite3.open(f.path, mode: OpenMode.readOnly);
      try {
        final v = db.select('PRAGMA user_version').single.values.single as int;
        final ok = db.select('PRAGMA integrity_check').single.values.single == 'ok';
        if (ok && v <= currentAppMaxSchema) {
          bestSnapshot = f;
          snapMsgCount = _safeCount(db, 'messages');
          snapMemCount = _safeCount(db, 'memories');
          break;
        }
      } finally {
        db.close();
      }
    } catch (_) {
      continue;
    }
  }

  return RollbackDbConflict(
    currentAppMaxSchema: currentAppMaxSchema,
    detectedDbSchema: detectedSchema,
    newerMessagesCount: (newMsgCount - snapMsgCount).clamp(0, newMsgCount),
    newerMemoriesCount: (newMemCount - snapMemCount).clamp(0, newMemCount),
    preservedNewDbCopyPath: preserved.path,
    preUpdateSnapshotPath: bestSnapshot?.path ?? '',
  );
}

bool _verifyDbIntegrity(
  File file, {
  int? expectedMinSchema,
  int? expectedMaxSchema,
  int? expectedExactSchema,
}) {
  if (!file.existsSync() || file.lengthSync() == 0) return false;
  try {
    final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
    try {
      final check = db.select('PRAGMA integrity_check').single.values.single;
      if (check != 'ok') return false;
      final v = db.select('PRAGMA user_version').single.values.single as int;
      if (expectedExactSchema != null && v != expectedExactSchema) return false;
      if (expectedMinSchema != null && v < expectedMinSchema) return false;
      if (expectedMaxSchema != null && v > expectedMaxSchema) return false;
      return true;
    } finally {
      db.close();
    }
  } catch (_) {
    return false;
  }
}

int _safeCount(Database db, String table) {
  try {
    return db.select('SELECT COUNT(*) FROM $table').single.values.single as int;
  } catch (_) {
    return 0;
  }
}

/// Restores [conflict.preUpdateSnapshotPath] ONLY after acquiring the global
/// data root lock and verifying both preserved copy and target snapshot integrity & schema.
Future<void> restoreSnapshotPreservingNewCopyImpl(
  DataRoot root,
  RollbackDbConflict conflict, {
  DataRoot? lockRoot,
}) async {
  final effectiveLockRoot = lockRoot ?? root;
  effectiveLockRoot.rootDir.createSync(recursive: true);
  final lock = effectiveLockRoot.instanceLockFile.openSync(mode: FileMode.append);
  var locked = false;
  try {
    try {
      lock.lockSync(FileLock.exclusive);
      locked = true;
    } on FileSystemException {
      throw StateError('检测到另一个实例正在读写该数据目录，已拒绝覆盖恢复。');
    }
    final backupsBase = p.canonicalize(root.backupsDir.path);
    root.backupsDir.createSync(recursive: true);
    if (conflict.preservedNewDbCopyPath.isNotEmpty) {
      final preserved = File(conflict.preservedNewDbCopyPath);
      if (!p.isWithin(backupsBase, p.canonicalize(preserved.path)) ||
          !_verifyDbIntegrity(
            preserved,
            expectedExactSchema: conflict.detectedDbSchema,
          )) {
        throw StateError('未找到完整且通过校验的新库副本，已拒绝执行快照恢复。');
      }
    } else {
      throw StateError('未找到完整且通过校验的新库副本，已拒绝执行快照恢复。');
    }
    // Re-check live DB under the exclusive global lock and capture a fresh
    // WAL-consistent snapshot so writes made between detection and user
    // confirmation are never lost.
    if (root.dbFile.existsSync()) {
      final ts = DateTime.now().microsecondsSinceEpoch;
      File? freshCopy;
      int liveSchema = 0;
      final roDb = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
      try {
        liveSchema =
            roDb.select('PRAGMA user_version').single.values.single as int;
        if (liveSchema > conflict.currentAppMaxSchema) {
          freshCopy = File(
            p.join(
              root.backupsDir.path,
              'preserved-newer-v$liveSchema-restore-$ts.sqlite3',
            ),
          );
          try {
            roDb.execute(
              "VACUUM INTO '${freshCopy.path.replaceAll("'", "''")}'",
            );
          } catch (e) {
            try {
              if (freshCopy.existsSync()) freshCopy.deleteSync();
            } catch (_) {}
            throw StateError('恢复锁内重新生成新库保护副本失败：$e。已中止快照恢复以保护最新数据。');
          }
        } else {
          throw StateError(
            '当前数据库版本（v$liveSchema）已兼容当前程序（<= v${conflict.currentAppMaxSchema}），已阻止快照覆盖，请重启程序重新核对。',
          );
        }
      } finally {
        roDb.close();
      }
      if (!_verifyDbIntegrity(freshCopy, expectedExactSchema: liveSchema)) {
        try {
          if (freshCopy.existsSync()) freshCopy.deleteSync();
        } catch (_) {}
        throw StateError('恢复锁内重新生成的新库保护副本未通过完整性校验，已中止快照恢复以保护最新数据。');
      }
    }
    final snap = File(conflict.preUpdateSnapshotPath);
    if (conflict.preUpdateSnapshotPath.isEmpty ||
        !p.isWithin(backupsBase, p.canonicalize(snap.path)) ||
        !_verifyDbIntegrity(
          snap,
          expectedMaxSchema: conflict.currentAppMaxSchema,
        )) {
      throw StateError('未找到可用的升级前兼容快照（或快照未通过完整性校验）。');
    }
    final staged = File('${root.dbFile.path}.restore-tmp');
    snap.copySync(staged.path);
    if (!_verifyDbIntegrity(
      staged,
      expectedMaxSchema: conflict.currentAppMaxSchema,
    )) {
      if (staged.existsSync()) staged.deleteSync();
      throw StateError('恢复临时文件校验失败，已中止覆盖。');
    }
    for (final sidecar in [
      File('${root.dbFile.path}-wal'),
      File('${root.dbFile.path}-shm'),
    ]) {
      if (sidecar.existsSync()) {
        try {
          sidecar.deleteSync();
        } catch (_) {}
      }
    }
    staged.renameSync(root.dbFile.path);
  } finally {
    if (locked) {
      try {
        lock.unlockSync();
      } catch (_) {}
    }
    lock.closeSync();
  }
}

/// Production [M4UpdateService] backed by Ed25519 manifest verification,
/// resumable SHA-256 package downloader, and isolated `updater.exe` handoff.
class LocalUpdateService implements M4UpdateService {
  LocalUpdateService({
    required this.store,
    this.dataRoot,
    this.lockRoot,
    this.manifestUrl,
    this.publicKeyBase64 = kDefaultUpdatePublicKeyBase64,
    this.currentVersion = kCurrentAppVersion,
    this.currentBuild = kCurrentBuildNumber,
    this.rollbackConflict,
    this.onExitRequested,
    this.shellPid,
    this.launchExe = 'companion.exe',
    this.ownerId,
  }) : _channel = (store?.preference('update_channel_beta') == true)
           ? UpdateChannel.beta
           : UpdateChannel.stable;

  final Store? store;
  final DataRoot? dataRoot;
  final DataRoot? lockRoot;
  final Uri? manifestUrl;
  final String publicKeyBase64;
  final String currentVersion;
  final int currentBuild;
  final RollbackDbConflict? rollbackConflict;
  final VoidCallback? onExitRequested;
  final int? shellPid;
  final String launchExe;
  final String? ownerId;

  int _opEpoch = 0;
  bool _installing = false;
  UpdateChannel _channel;
  UpdatePhase _phase = UpdatePhase.idle;
  VerifiedUpdateManifest? _manifest;
  VerifiedUpdateManifest? _verifiedPackageManifest;
  String? _packageUrl;
  File? _verifiedPackage;
  double _progress = 0;
  String? _error;

  @override
  UpdateUiState currentState() => UpdateUiState(
    currentVersion: '$currentVersion+$currentBuild',
    channel: _channel,
    phase: _phase,
    manifest: _manifest,
    downloadProgress: _progress,
    errorMessage: _error,
    rollbackConflict: rollbackConflict,
  );

  @override
  Future<UpdateUiState> setChannel(UpdateChannel channel) async {
    if (_installing) {
      throw StateError('正在准备安装更新，请勿切换通道。');
    }
    _opEpoch++;
    _channel = channel;
    _manifest = null;
    _verifiedPackageManifest = null;
    _packageUrl = null;
    _verifiedPackage = null;
    _progress = 0;
    _error = null;
    _phase = UpdatePhase.idle;
    store?.setPreference('update_channel_beta', channel == UpdateChannel.beta);
    return currentState();
  }

  @override
  Future<UpdateUiState> checkForUpdates() async {
    if (_installing) {
      throw StateError('正在准备安装更新，请勿重新检查版本。');
    }
    final epoch = ++_opEpoch;
    final url = manifestUrl;
    if (url == null) {
      _phase = UpdatePhase.idle;
      _manifest = null;
      _verifiedPackageManifest = null;
      _packageUrl = null;
      _verifiedPackage = null;
      _error = '尚未配置签名更新源（请在构建时注入 ASTRALIS_UPDATE_MANIFEST_URL 与 Ed25519 公钥）。';
      return currentState();
    }
    final activeChannel = _channel;
    _phase = UpdatePhase.checking;
    _error = null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.getUrl(url);
      final res = await req.close();
      if (epoch != _opEpoch) return currentState();
      if (res.statusCode != HttpStatus.ok) {
        throw HttpException('无法拉取更新清单（HTTP ${res.statusCode}）', uri: url);
      }
      final body = await utf8.decoder.bind(res).join();
      if (epoch != _opEpoch) return currentState();
      final decoded = Map<String, Object?>.from(jsonDecode(body) as Map);
      Map<String, Object?> raw = decoded;
      if (decoded['channels'] is Map) {
        final channels = Map<String, Object?>.from(decoded['channels'] as Map);
        final selectedKey =
            activeChannel == UpdateChannel.beta ? 'beta' : 'stable';
        final picked = channels[selectedKey];
        if (picked is! Map) {
          throw FormatException('更新索引未包含当前通道（$selectedKey）的清单。');
        }
        raw = Map<String, Object?>.from(picked);
      }
      final verified = await verifySignedManifest(
        raw,
        publicKeyBase64: publicKeyBase64,
      );
      if (epoch != _opEpoch) return currentState();
      if (activeChannel == UpdateChannel.stable &&
          verified.channel != UpdateChannel.stable) {
        throw const FormatException('当前为稳定通道，已拒绝非稳定通道清单。');
      }
      if (!meetsMinVersion(
        minAppVersion: verified.minAppVersion,
        currentVersion: currentVersion,
      )) {
        _phase = UpdatePhase.failed;
        _error = '当前版本过低，需手动安装 v${verified.minAppVersion} 后再使用自动更新。';
        return currentState();
      }
      if (!isStrictlyNewerVersion(
        candidateVersion: verified.version,
        candidateBuild: verified.buildNumber,
        currentVersion: currentVersion,
        currentBuild: currentBuild,
      )) {
        _phase = UpdatePhase.upToDate;
        _manifest = null;
        return currentState();
      }
      _manifest = verified;
      _packageUrl = raw['package_url'] as String?;
      _phase = UpdatePhase.available;
      return currentState();
    } catch (e) {
      if (epoch != _opEpoch) return currentState();
      _phase = UpdatePhase.failed;
      _manifest = null;
      _verifiedPackageManifest = null;
      _error = '$e';
      return currentState();
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<UpdateUiState> downloadAndVerify() async {
    if (_installing) {
      throw StateError('正在准备安装更新，请勿重复下载。');
    }
    final epoch = ++_opEpoch;
    final manifest = _manifest;
    final pkgUrl = _packageUrl;
    if (manifest == null || !manifest.signatureVerified || pkgUrl == null) {
      _phase = UpdatePhase.failed;
      _error = '更新清单未通过验签，已阻止下载。';
      return currentState();
    }
    _phase = UpdatePhase.downloading;
    _progress = 0;
    _error = null;
    try {
      final dir = Directory(
        p.join(Directory.systemTemp.path, 'astralis_updates'),
      );
      dir.createSync(recursive: true);
      final file = File(
        p.join(
          dir.path,
          'astralis-${manifest.version}-e$epoch-${DateTime.now().microsecondsSinceEpoch}.zip',
        ),
      );
      final downloaded = await downloadAndVerifyPackage(
        url: Uri.parse(pkgUrl),
        targetFile: file,
        expectedSize: manifest.sizeBytes,
        expectedSha256: manifest.sha256,
        onProgress: (v) {
          if (epoch == _opEpoch) _progress = v;
        },
      );
      if (epoch != _opEpoch) {
        try {
          if (downloaded.existsSync()) downloaded.deleteSync();
        } catch (_) {}
        return currentState();
      }
      final prevPkg = _verifiedPackage;
      if (prevPkg != null &&
          prevPkg.path != downloaded.path &&
          prevPkg.existsSync()) {
        try {
          prevPkg.deleteSync();
        } catch (_) {}
      }
      _verifiedPackage = downloaded;
      _verifiedPackageManifest = manifest;
      _progress = 1;
      _phase = UpdatePhase.readyToInstall;
      return currentState();
    } catch (e) {
      if (epoch != _opEpoch) return currentState();
      _phase = UpdatePhase.failed;
      _error = '$e';
      return currentState();
    }
  }

  @override
  Future<void> launchInstallerAndExit() async {
    if (_installing) {
      throw StateError('更新安装器已在启动中，请勿重复操作。');
    }
    final pkg = _verifiedPackage;
    final manifest = _manifest;
    final pkgManifest = _verifiedPackageManifest;
    final s = store;
    final epoch = _opEpoch;
    final expectedChannel = _channel;
    if (_phase != UpdatePhase.readyToInstall ||
        pkg == null ||
        !pkg.existsSync() ||
        manifest == null ||
        pkgManifest == null ||
        !manifest.signatureVerified ||
        s == null) {
      throw StateError('尚未准备好已校验的安装包。');
    }
    if ((expectedChannel == UpdateChannel.stable &&
            manifest.channel != UpdateChannel.stable) ||
        pkgManifest.version != manifest.version ||
        pkgManifest.buildNumber != manifest.buildNumber ||
        pkgManifest.sha256 != manifest.sha256 ||
        pkgManifest.sizeBytes != manifest.sizeBytes) {
      throw StateError('安装包与当前更新清单不一致，请重新检查并下载更新。');
    }
    _installing = true;
    try {
      final actualSize = pkg.lengthSync();
      if (actualSize != manifest.sizeBytes) {
        throw StateError('安装包安装前完整性复核失败：文件大小不一致，已中止安装。');
      }
      final actualDigest = (await crypto.sha256.bind(pkg.openRead()).first)
          .toString()
          .toLowerCase();
      if (actualDigest != manifest.sha256.toLowerCase()) {
        throw StateError('安装包安装前完整性复核失败：SHA-256 不一致，已中止安装。');
      }
      if (epoch != _opEpoch ||
          _channel != expectedChannel ||
          _phase != UpdatePhase.readyToInstall ||
          !identical(_manifest, manifest) ||
          !identical(_verifiedPackage, pkg)) {
        throw StateError('校验期间更新状态已发生变化，已中止安装，请重新核对。');
      }
      final appDir = File(Platform.resolvedExecutable).parent;
      final appCanon = p.canonicalize(appDir.path);
      final dataCanon = p.canonicalize(s.dataRoot.rootDir.path);
      final portableDir = DataRoot.portableDirectory(
        File(Platform.resolvedExecutable),
      );
      final sameLevelPortable =
          File(p.join(appDir.path, 'portable.flag')).existsSync() ||
          Directory(p.join(appDir.path, 'userdata')).existsSync() ||
          p.equals(dataCanon, appCanon) ||
          p.isWithin(appCanon, dataCanon) ||
          (portableDir != null &&
              p.isWithin(appCanon, p.canonicalize(portableDir.path)));
      if (sameLevelPortable) {
        throw StateError(
          '检测到便携用户数据位于程序目录内部，已阻止整目录替换。请将 portable.flag 与 userdata/ 放在程序目录上一级或使用独立安装目录后再更新。',
        );
      }
      final updaterExe = File(p.join(appDir.path, 'updater.exe'));
      if (!updaterExe.existsSync()) {
        throw StateError('未找到独立安装器 updater.exe。');
      }
      // Create a consistent VACUUM INTO pre-update DB snapshot before handoff.
      s.dataRoot.backupsDir.createSync(recursive: true);
      final ts = DateTime.now().microsecondsSinceEpoch;
      final snap = File(
        p.join(
          s.dataRoot.backupsDir.path,
          'pre-update-$currentVersion-v${Store.schemaVersion}-$ts.sqlite3',
        ),
      );
      s.snapshot(snap);

      final backupDir = Directory(p.join(appDir.parent.path, 'app_prev'));
      final logFile = File(p.join(s.dataRoot.backupsDir.path, 'update.log'));
      // Copy updater.exe to temp so running updater does not lock appDir against
      // atomic Directory.Move on Windows.
      final tempUpdater = File(
        p.join(Directory.systemTemp.path, 'astralis_updater_$ts.exe'),
      );
      updaterExe.copySync(tempUpdater.path);
      final pidList = [
        pid,
        if (shellPid != null && shellPid! > 0) shellPid!,
      ].join(',');
      final launchArgs = <String>[
        '--pids',
        pidList,
        '--app-dir',
        appDir.path,
        '--pkg',
        pkg.path,
        '--backup-dir',
        backupDir.path,
        '--launch-exe',
        launchExe,
        '--log',
        logFile.path,
        if (ownerId != null && ownerId!.isNotEmpty) ...['--owner-id', ownerId!],
      ];
      await Process.start(
        tempUpdater.path,
        launchArgs,
        mode: ProcessStartMode.detached,
        workingDirectory: Directory.systemTemp.path,
      );
      onExitRequested?.call();
    } catch (_) {
      _installing = false;
      rethrow;
    }
  }

  @override
  Future<void> remindLater() async {
    _phase = UpdatePhase.idle;
  }

  @override
  Future<void> restoreSnapshotPreservingNewCopy(
    RollbackDbConflict conflict,
  ) async {
    final root = dataRoot ?? store?.dataRoot;
    if (root == null) {
      throw StateError('未指定数据目录。');
    }
    await restoreSnapshotPreservingNewCopyImpl(
      root,
      conflict,
      lockRoot: lockRoot,
    );
  }
}

typedef VoidCallback = void Function();
