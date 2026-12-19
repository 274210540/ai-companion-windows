import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'contracts/m2_accounts_contract.dart';
import 'legacy_importer.dart';
import 'profiles.dart';
import 'store.dart' show Store;
import 'updater.dart' show kCurrentAppVersion;

const _mb = 1024 * 1024;
const _dbName = 'companion.sqlite3';
const _manifest = 'manifest.json';
const _sums = 'checksums.json';
const _encrypted = 'secrets.enc';
const _invalid = FormatException('备份内容或校验值无效。');
String _hash(List<int> data) => sha256.convert(data).toString();
typedef _Files = Map<String, List<int>>;

bool _avatar(String name) =>
    RegExp(r'^avatars/[A-Za-z0-9_-]{1,128}\.(image|png)$').hasMatch(name) &&
    !RegExp(
      r'^avatars/(con|prn|aux|nul|com[1-9]|lpt[1-9])\.',
      caseSensitive: false,
    ).hasMatch(name);
void _checkEntry(String name, int size) {
  if (!const {_dbName, _manifest, _sums, _encrypted}.contains(name) &&
      !_avatar(name)) {
    throw _invalid;
  }
  if (size < 1 ||
      size >
          (name == _dbName
                  ? 128
                  : _avatar(name)
                  ? 10
                  : 2) *
              _mb) {
    throw _invalid;
  }
}

Uint8List _encode(_Files entries) {
  entries[_sums] = utf8.encode(
    jsonEncode({for (final e in entries.entries) e.key: _hash(e.value)}),
  );
  final zip = Archive();
  var size = 0;
  for (final entry in entries.entries) {
    _checkEntry(entry.key, entry.value.length);
    size += entry.value.length;
    if (size > 240 * _mb || entries.length > 2048) {
      throw const FormatException('备份超过容量限制。');
    }
    zip.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(zip);
}

_Files _decode(Uint8List bytes) {
  final names = <String>{};
  final out = <String, List<int>>{};
  var total = 0;
  final dir = ZipDirectory();
  for (final entry in dir.headers(InputMemoryStream(bytes), verify: true)) {
    final name = entry.filename;
    _checkEntry(name, entry.uncompressedSize);
    total += entry.uncompressedSize;
    final mode = entry.externalFileAttributes >> 16 & 0xf000;
    if (!names.add(name.toLowerCase()) ||
        names.length > 2048 ||
        total > 240 * _mb ||
        (mode != 0 && mode != 0x8000) ||
        entry.generalPurposeBitFlag & 1 != 0 ||
        !const [0, 8].contains(entry.compressionMethod)) {
      throw _invalid;
    }
    final file = entry.file;
    if (file == null ||
        file.filename != name ||
        file.uncompressedSize != entry.uncompressedSize) {
      throw _invalid;
    }
    final data = file.getStream().toUint8List();
    if (data.length != entry.uncompressedSize ||
        getCrc32(data) != entry.crc32) {
      throw _invalid;
    }
    out[name] = data;
  }
  if (!out.keys.toSet().containsAll([_sums, _manifest, _dbName])) {
    throw _invalid;
  }
  final sums = jsonDecode(utf8.decode(out.remove(_sums)!));
  if (sums is! Map ||
      sums.length != out.length ||
      out.entries.any((e) => sums[e.key] != _hash(e.value))) {
    throw _invalid;
  }
  return out;
}

Future<_Files> _readArchive(String path, String expected) =>
    Isolate.run(() async {
      final file = File(path);
      if (await file.length() > 256 * _mb) throw _invalid;
      final bytes = await file.readAsBytes();
      if (_hash(bytes) != expected) throw const FormatException('文件已改变，请重新预览。');
      return _decode(bytes);
    });

Future<List<int>> _seal(
  Map<String, String> secrets,
  String password,
  List<int> associated,
) async {
  final salt = randomBytes(16);
  final key = SecretKey(await deriveKeyBytes(password, salt));
  final box = await AesGcm.with256bits().encrypt(
    utf8.encode(jsonEncode(secrets)),
    secretKey: key,
    nonce: randomBytes(12),
    aad: associated,
  );
  return [...salt, ...box.concatenation()];
}

Future<Map<String, String>> _unlock(
  List<int> data,
  String? password,
  List<int> associated,
) async {
  if (password == null || password.isEmpty || data.length < 45) {
    throw const FormatException('请输入备份口令。');
  }
  final key = SecretKey(await deriveKeyBytes(password, data.sublist(0, 16)));
  final box = SecretBox.fromConcatenation(
    data.sublist(16),
    nonceLength: 12,
    macLength: 16,
  );
  try {
    final bytes = await AesGcm.with256bits().decrypt(
      box,
      secretKey: key,
      aad: associated,
    );
    return (jsonDecode(utf8.decode(bytes)) as Map).cast<String, String>();
  } on SecretBoxAuthenticationError {
    throw const FormatException('备份口令错误或数据已变化。');
  }
}

class BackupArchive implements M2BackupService {
  BackupArchive(this.manager);
  final ProfileManager manager;
  String? _digest;
  BackupDryRunPreview? _preview;
  String get _installation => _hash(utf8.encode(manager.instanceId));
  @override
  Future<String> exportArchive(BackupExportRequest request) async {
    final store = manager.store!;
    final root = store.dataRoot;
    final path = request.destinationPath;
    if (!path.toLowerCase().endsWith('.aipartner.zip') ||
        p.isWithin(manager.dataRootDisplayPath, p.absolute(path))) {
      throw const FormatException('请选择数据目录以外的 .aipartner.zip 文件。');
    }
    if (request.includeEncryptedSecrets &&
        (request.passphrase?.trim().length ?? 0) < 8) {
      throw const FormatException('独立口令至少需要 8 位。');
    }
    final work = root.exportsDir.createTempSync('export-');
    try {
      final snapshot = File(p.join(work.path, _dbName));
      store.snapshot(snapshot);
      final counts = inspectDatabase(snapshot, thorough: true);
      _checkEntry(_dbName, snapshot.lengthSync());
      final entries = <String, List<int>>{_dbName: snapshot.readAsBytesSync()};
      final db = sqlite3.open(snapshot.path, mode: OpenMode.readOnly);
      final secrets = <String, String>{};
      try {
        var total = snapshot.lengthSync();
        final avatarFiles = <String>{};
        for (final row in db.select(
          'SELECT DISTINCT avatar FROM partners WHERE avatar IS NOT NULL',
        )) {
          final raw = row['avatar'];
          if (raw is String && raw.isNotEmpty) avatarFiles.add(raw);
        }
        try {
          for (final row in db.select(
            'SELECT DISTINCT avatar_path FROM rp_characters WHERE avatar_path IS NOT NULL',
          )) {
            final raw = row['avatar_path'];
            if (raw is String && raw.isNotEmpty && _avatar('avatars/$raw')) {
              avatarFiles.add(raw);
            }
          }
        } catch (_) {}
        for (final rawName in avatarFiles) {
          final name = 'avatars/$rawName';
          if (!_avatar(name)) throw _invalid;
          final file = store.avatarFile(rawName);
          if (!file.existsSync()) continue;
          if (FileSystemEntity.isLinkSync(file.path)) throw _invalid;
          _checkEntry(name, file.lengthSync());
          total += file.lengthSync();
          if (total > 239 * _mb) throw _invalid;
          entries[name] = file.readAsBytesSync();
        }
        if (request.includeEncryptedSecrets) {
          for (final row in db.select('SELECT secret_ref FROM api_providers')) {
            final ref = row['secret_ref'] as String;
            final value = await manager.credentials.read(
              key: root.secretKey(ref),
            );
            if (value != null) secrets[ref] = value;
          }
        }
      } finally {
        db.close();
      }
      final manifest = utf8.encode(
        jsonEncode({
          'format_version': 1,
          'app_version': kCurrentAppVersion,
          'schema_version': Store.schemaVersion,
          'exported_at': DateTime.now().toUtc().toIso8601String(),
          'counts': counts,
          'source_device_fingerprint_hash': _installation,
          'database_sha256': _hash(entries[_dbName]!),
          'includes_encrypted_secrets': request.includeEncryptedSecrets,
        }),
      );
      entries[_manifest] = manifest;
      if (request.includeEncryptedSecrets) {
        entries[_encrypted] = await _seal(
          secrets,
          request.passphrase!,
          manifest,
        );
      }
      final bytes = await Isolate.run(() => _encode(entries));
      if (store != manager.store) throw StateError('账户已切换，导出中止。');
      final part = File('$path.${DateTime.now().microsecondsSinceEpoch}.part');
      try {
        part.writeAsBytesSync(bytes, flush: true);
        part.renameSync(path);
      } finally {
        if (part.existsSync()) part.deleteSync();
      }
      return path;
    } finally {
      if (work.existsSync()) work.deleteSync(recursive: true);
    }
  }

  // Do not install executable schema objects supplied by an untrusted ZIP.
  void _verifySchema(Database candidate, Directory scratch) {
    final template = Directory(p.join(scratch.path, 'empty'));
    Store.open(template).close();
    final known = sqlite3.open(
      p.join(template.path, _dbName),
      mode: OpenMode.readOnly,
    );
    try {
      String signature(Database db) => jsonEncode(
        db.select("""
        SELECT type,name,CASE WHEN type IN ('trigger','view') THEN sql ELSE '' END AS code
        FROM sqlite_master WHERE type IN ('trigger','view','table')
        AND name NOT LIKE 'sqlite_%' ORDER BY type,name"""),
      );
      if (signature(candidate) != signature(known) ||
          candidate
              .select(
                "SELECT 1 FROM sqlite_master WHERE upper(sql) LIKE 'CREATE VIRTUAL TABLE%'",
              )
              .isNotEmpty) {
        throw const FormatException('备份的数据库结构与当前版本不匹配。');
      }
    } finally {
      known.close();
    }
  }

  @override
  Future<BackupDryRunPreview> previewArchive(String archivePath) async {
    _preview = null;
    final active = manager.store!;
    final file = File(archivePath);
    if (await file.length() > 256 * _mb) throw _invalid;
    final bytes = await file.readAsBytes();
    final digest = _hash(bytes);
    final entries = await Isolate.run(() => _decode(bytes));
    final manifest = jsonDecode(utf8.decode(entries[_manifest]!)) as Metadata;
    final sourceSchema = manifest['schema_version'];
    if (manifest['format_version'] != 1 ||
        sourceSchema is! int ||
        sourceSchema < 12 ||
        sourceSchema > Store.schemaVersion ||
        manifest['includes_encrypted_secrets'] !=
            entries.containsKey(_encrypted) ||
        manifest['database_sha256'] != _hash(entries[_dbName]!)) {
      throw _invalid;
    }
    if (active != manager.store) throw StateError('账户已变化。');
    final temp = active.dataRoot.exportsDir.createTempSync('preview-');
    try {
      final copy = File(p.join(temp.path, _dbName))
        ..writeAsBytesSync(entries[_dbName]!);
      final initialCounts = inspectDatabase(copy, thorough: true);
      final rawVer = initialCounts['schema'] ?? 0;
      if (rawVer != sourceSchema ||
          rawVer < 12 ||
          rawVer > Store.schemaVersion) {
        throw _invalid;
      }
      verifyCounts(
        (manifest['counts'] as Map).cast<String, int>(),
        initialCounts,
      );
      File verifiedDbFile = copy;
      if (rawVer < Store.schemaVersion) {
        final migDir = Directory(p.join(temp.path, 'migrated'))
          ..createSync(recursive: true);
        final migDb = File(p.join(migDir.path, _dbName));
        copy.copySync(migDb.path);
        final opened = Store.open(migDir);
        opened.close();
        verifiedDbFile = migDb;
      }
      final counts = inspectDatabase(verifiedDbFile, thorough: true);
      if (counts['schema'] != Store.schemaVersion) throw _invalid;
      final names = active.partners().map((p) => p['name']).toSet();
      final db = sqlite3.open(verifiedDbFile.path, mode: OpenMode.readOnly);
      var conflicts = 0;
      try {
        db.execute('PRAGMA trusted_schema=OFF');
        _verifySchema(db, temp);
        for (final p in db.select('SELECT name,avatar FROM partners')) {
          if (names.contains(p['name'])) conflicts++;
          if (p['avatar'] != null &&
              !entries.containsKey('avatars/${p['avatar']}')) {
            throw _invalid;
          }
        }
        try {
          for (final rc in db.select(
            'SELECT avatar_path FROM rp_characters WHERE avatar_path IS NOT NULL',
          )) {
            final ap = rc['avatar_path'];
            if (ap is String &&
                ap.isNotEmpty &&
                _avatar('avatars/$ap') &&
                !entries.containsKey('avatars/$ap')) {
              // Missing optional RP avatar file should not block legacy import.
            }
          }
        } catch (_) {}
      } finally {
        db.close();
      }
      _digest = digest;
      return _preview = BackupDryRunPreview(
        archivePath: archivePath,
        formatVersion: 1,
        sourceAppVersion: manifest['app_version'],
        sourceSchemaVersion: rawVer,
        exportedAt: DateTime.parse(manifest['exported_at']).toLocal(),
        includesEncryptedSecrets: entries.containsKey(_encrypted),
        crossDeviceRequiresReauth:
            manifest['source_device_fingerprint_hash'] != _installation,
        partnerCount: counts['partners']!,
        sessionCount: counts['sessions']!,
        messageCount: counts['messages']!,
        memoryCount: counts['memories']!,
        conflictNotes: [
          if (rawVer < Store.schemaVersion)
            '检测到旧版 Schema v$rawVer，导入时将在临时目录自动升级至 v${Store.schemaVersion} 并校验完整性。',
          if (conflicts > 0) '当前账户有 $conflicts 位同名伙伴，导入新账户不会覆盖。',
          '恢复后需重新授权电脑能力，主动消息默认暂停。',
        ],
      );
    } finally {
      temp.deleteSync(recursive: true);
    }
  }

  @override
  Future<ProfileSummary> importArchive({
    required BackupDryRunPreview preview,
    required BackupImportStrategy strategy,
    required String targetProfileName,
    String? passphrase,
  }) async {
    if (!identical(preview, _preview) || _digest == null) {
      throw StateError('请重新预览备份。');
    }
    if (strategy != BackupImportStrategy.asNewProfile) {
      throw StateError('仅允许导入为独立账户。');
    }
    final path = preview.archivePath, digest = _digest!;
    final entries = await _readArchive(path, digest);
    final secrets = entries.containsKey(_encrypted)
        ? await _unlock(entries[_encrypted]!, passphrase, entries[_manifest]!)
        : <String, String>{};
    final profile = await manager.stageProfile(
      targetProfileName,
      populate: (root) async {
        root.dbFile.writeAsBytesSync(entries[_dbName]!, flush: true);
        // Upgrade older supported schemas (v12/v13) in an isolated temp dir.
        final preCounts = inspectDatabase(root.dbFile, thorough: true);
        if ((preCounts['schema'] ?? 0) < Store.schemaVersion) {
          final scratch = root.exportsDir.createTempSync('import-mig-');
          try {
            final migDb = File(p.join(scratch.path, _dbName));
            root.dbFile.copySync(migDb.path);
            final upgraded = Store.open(scratch);
            upgraded.close();
            migDb.copySync(root.dbFile.path);
          } finally {
            if (scratch.existsSync()) scratch.deleteSync(recursive: true);
          }
        }
        for (final entry in entries.entries.where((e) => _avatar(e.key))) {
          root.avatarsDir.createSync(recursive: true);
          File(p.join(root.avatarsDir.path, p.basename(entry.key)))
              .writeAsBytesSync(entry.value, flush: true);
        }
        final db = sqlite3.open(root.dbFile.path);
        try {
          db.execute("""PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON;
          BEGIN IMMEDIATE;
          DELETE FROM authorized_paths;DELETE FROM device_scopes;DELETE FROM task_sources;
          DELETE FROM action_approvals;DELETE FROM tool_runs;DELETE FROM partner_permissions;
          UPDATE tool_global_settings SET enabled=0;
          UPDATE tool_permissions SET enabled=0,demo_scope=0;
          INSERT OR REPLACE INTO contact_options(name,value) VALUES('pause',1);
          INSERT OR REPLACE INTO contact_options(name,value) VALUES('tray',0);
          COMMIT;""");
          for (final row in db.select('SELECT secret_ref FROM api_providers')) {
            final ref = row['secret_ref'] as String;
            if (secrets[ref] case final key?) {
              await manager.credentials.write(
                key: root.secretKey(ref),
                value: key,
              );
            }
          }
        } finally {
          db.close();
        }
        inspectDatabase(root.dbFile, thorough: true);
      },
    );
    _preview = null;
    return profile;
  }
}
