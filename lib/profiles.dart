import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:sqlite3/sqlite3.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import 'contracts/m2_accounts_contract.dart';
import 'contracts/m4_updater_contract.dart';
import 'data_root.dart';
import 'store.dart' show Store;
import 'updater.dart';

List<int> randomBytes(int size) {
  final random = Random.secure();
  return List.generate(size, (_) => random.nextInt(256));
}

Future<List<int>> deriveKeyBytes(String password, List<int> salt) =>
    Isolate.run(() async {
      final key = await Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 210000,
        bits: 256,
      ).deriveKeyFromPassword(password: password, nonce: salt);
      return key.extractBytes();
    });

typedef Metadata = Map<String, dynamic>;

class ProfileManager extends ChangeNotifier implements M2AccountsRepository {
  ProfileManager(
    this.home, {
    this.legacy,
    this.credentials = const FlutterSecureStorage(),
    this.ownsGlobalInstanceLock = false,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;
  final DataRoot home;
  final DataRoot? legacy;
  final FlutterSecureStorage credentials;
  final bool ownsGlobalInstanceLock;
  final DateTime Function() _clock;
  final _profiles = <String, Metadata>{};
  String? _active;
  Store? _store;
  Store? get store => _store;
  int _sessionEpoch = 0;
  int get epoch => _sessionEpoch;
  bool _busy = false;
  int _inFlightNativeWrites = 0;
  bool _updateInstallLocked = false;
  Completer<void>? _idleWaiter;
  bool transitioning = false;

  /// When true, all mutating profile & native Store operations are rejected
  /// until the update install barrier is released.
  bool get updateInstallLocked => _updateInstallLocked;
  set updateInstallLocked(bool value) {
    if (_updateInstallLocked == value) return;
    _updateInstallLocked = value;
    notifyListeners();
  }

  /// True while an exclusive profile operation or tracked native write is active.
  bool get hasInFlightOp => _busy || _inFlightNativeWrites > 0;

  void _notifyIdleIfReady() {
    if (_busy || _inFlightNativeWrites > 0) return;
    final waiter = _idleWaiter;
    _idleWaiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  /// Runs an async native Store/credential mutation under the global install barrier
  /// so `waitForIdle` drains already-entered writes and rejects new ones during install.
  Future<T> runNativeMutation<T>(Future<T> Function() work) async {
    if (_updateInstallLocked) {
      throw StateError('正在准备安装更新，请稍候…');
    }
    _inFlightNativeWrites++;
    try {
      return await work();
    } finally {
      _inFlightNativeWrites--;
      if (_inFlightNativeWrites < 0) _inFlightNativeWrites = 0;
      _notifyIdleIfReady();
    }
  }

  /// Waits until any in-flight exclusive profile op or tracked native write
  /// completes, or throws [TimeoutException] if it exceeds [timeout].
  Future<void> waitForIdle(Duration timeout) async {
    if (!hasInFlightOp) return;
    final waiter = (_idleWaiter ??= Completer<void>()).future;
    await waiter.timeout(timeout);
  }

  /// Safely restores an inactive conflicting profile's pre-update snapshot
  /// while coordinating with this running instance's exclusive global lock
  /// (never self-deadlocking on `home.instanceLockFile` and never bypassing
  /// target profile locking).
  Future<void> restoreInactiveProfileSnapshot(
    String profileId,
    RollbackDbConflict conflict,
  ) => _exclusive(() async {
    _row(profileId);
    if (profileId == _active && _store != null) {
      throw StateError('目标账户当前处于打开状态，请先切换到其他账户再执行恢复。');
    }
    final targetRoot = dataRootFor(profileId);
    await restoreSnapshotPreservingNewCopyImpl(
      targetRoot,
      conflict,
      lockRoot: ownsGlobalInstanceLock ? targetRoot : home,
    );
  });
  Future<void> Function()? detached;
  bool legacyImported = false;
  int get _now => _clock().millisecondsSinceEpoch;
  String get instanceId => _instanceId;
  late String _instanceId;
  File get _index =>
      File(p.join(dataRootDisplayPath, 'global', 'profiles_index.json'));
  Directory get _profilesDir =>
      Directory(p.join(dataRootDisplayPath, 'profiles'));
  @override
  bool get isPortableMode => home.isPortable;
  @override
  String get dataRootDisplayPath => home.rootDir.path;
  @override
  String get manualReleasesUrl =>
      'https://github.com/274210540/ai-companion-windows/releases/latest';

  static String _newId() => base64Url.encode(randomBytes(18));
  static String _name(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw StateError('账户名称需为 1 至 40 个字符。');
    }
    return trimmed;
  }

  DataRoot _root(String id, {bool staging = false}) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{24}$').hasMatch(id)) {
      throw const FormatException('账户编号无效');
    }
    final dir = Directory(p.join(_profilesDir.path, staging ? '.new-$id' : id));
    if (FileSystemEntity.isLinkSync(dir.path)) throw StateError('账户目录不能为链接。');
    return DataRoot(
      dir,
      isPortable: isPortableMode,
      secretNamespace: 'profile_${id}_',
    );
  }

  DataRoot dataRootFor(String id) {
    _row(id);
    return _root(id);
  }

  Metadata _row(String id) => _profiles[id] ?? (throw StateError('本地账户不存在。'));
  ProfileSummary _summary(Metadata row) => ProfileSummary(
    id: row['id'],
    displayName: row['display_name'],
    hasPin: row['pin_hash'] != null,
    lastUsedAt: DateTime.fromMillisecondsSinceEpoch(row['last_used_at']),
    isActive: row['id'] == _active,
  );
  @override
  List<ProfileSummary> listProfiles() =>
      _profiles.values.map(_summary).toList();
  @override
  ProfileSummary activeProfile() => _summary(_row(_active!));

  void _save() {
    final file = _index;
    file.parent.createSync(recursive: true);
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(
      jsonEncode({
        'installation': _instanceId,
        'last_active_id': _active,
        'legacy_imported': legacyImported,
        'profiles': _profiles.values.toList(),
      }),
      flush: true,
    );
    tmp.renameSync(file.path);
  }

  Future<void> initialize() async {
    _profilesDir.createSync(recursive: true);
    if (_index.existsSync()) {
      final index = jsonDecode(_index.readAsStringSync()) as Metadata;
      _instanceId = index['installation'] as String;
      legacyImported = index['legacy_imported'] == true;
      for (final row in (index['profiles'] as List).cast<Metadata>()) {
        final id = row['id'] as String;
        _root(id);
        if (_profiles.containsKey(id)) throw const FormatException('账户编号重复');
        _profiles[id] = row;
      }
      _active = index['last_active_id'] as String;
    } else {
      _instanceId = _newId();
      await createProfile(displayName: '我的账户');
    }
    if (!activeProfile().hasPin) await switchProfile(_active!);
  }

  Future<T> _exclusive<T>(Future<T> Function() work) async {
    if (_updateInstallLocked) {
      throw StateError('正在准备安装更新，请稍候…');
    }
    if (_busy) throw StateError('请等当前账户操作完成。');
    _busy = true;
    try {
      return await work();
    } finally {
      _busy = false;
      _notifyIdleIfReady();
    }
  }

  Future<void> _verify(Metadata row, String? pin) async {
    if (row['pin_hash'] == null) return;
    final wait = (row['cooldown'] as int? ?? 0) - _now;
    if (wait > 0) throw StateError('请 ${(wait / 1000).ceil()} 秒后再试。');
    final digest = await deriveKeyBytes(
      pin ?? '',
      base64Decode(row['pin_salt']),
    );
    if (!constantTimeBytesEquality.equals(
      digest,
      base64Decode(row['pin_hash']),
    )) {
      final failures = (row['failures'] as int? ?? 0) + 1;
      row['failures'] = failures;
      if (failures >= 5) {
        row['cooldown'] = _now + 30000 * (1 << min(7, failures - 5));
      }
      _save();
      throw StateError('PIN 不正确。');
    }
    row.remove('failures');
    row.remove('cooldown');
  }

  @override
  Future<ProfileSummary> createProfile({
    required String displayName,
    String? pin,
  }) => stageProfile(displayName, pin: pin);

  Future<ProfileSummary> stageProfile(
    String name, {
    String? pin,
    bool fromLegacy = false,
    Future<void> Function(DataRoot root)? populate,
  }) => _exclusive(() async {
    final label = _name(name);
    if (pin != null && (pin.trim().length < 4 || pin.length > 128)) {
      throw StateError('PIN 长度需为 4 至 128 位。');
    }
    final id = _newId();
    final salt = randomBytes(16);
    final row = <String, dynamic>{
      'id': id,
      'display_name': label,
      'created_at': _now,
      'last_used_at': _now,
      if (pin != null) ...{
        'pin_salt': base64Encode(salt),
        'pin_hash': base64Encode(await deriveKeyBytes(pin, salt)),
      },
    };
    final temp = _root(id, staging: true), target = _root(id);
    final previous = _active, imported = legacyImported;
    temp.rootDir.createSync();
    var moved = false;
    try {
      temp.avatarsDir.createSync();
      temp.backupsDir.createSync();
      temp.exportsDir.createSync();
      if (populate == null) {
        Store.openRoot(temp).close();
      } else {
        await populate(temp);
      }
      if (!temp.dbFile.existsSync()) throw StateError('账户数据库未创建。');
      temp.rootDir.renameSync(target.rootDir.path);
      moved = true;
      _profiles[id] = row;
      _active ??= id;
      if (fromLegacy) legacyImported = true;
      _save();
      notifyListeners();
      return _summary(row);
    } catch (_) {
      _profiles.remove(id);
      _active = previous;
      legacyImported = imported;
      final failed = moved ? target : temp;
      try {
        await _removeSecrets(failed);
      } catch (_) {
        /* Incomplete staging database. */
      }
      if (failed.rootDir.existsSync()) {
        failed.rootDir.deleteSync(recursive: true);
      }
      rethrow;
    }
  });

  Future<void> _removeSecrets(DataRoot root) async {
    if (!root.dbFile.existsSync()) return;
    final db = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
    try {
      for (final row in db.select('SELECT secret_ref FROM api_providers')) {
        await credentials.delete(
          key: root.secretKey(row['secret_ref'] as String),
        );
      }
    } finally {
      db.close();
    }
  }

  Future<void> _detach() async {
    final old = _store;
    _sessionEpoch++;
    _store = null;
    transitioning = true;
    notifyListeners();
    try {
      if (old != null) await detached?.call();
    } finally {
      old?.close();
    }
  }

  @override
  Future<void> switchProfile(String profileId, {String? pin}) =>
      _exclusive(() async {
        if (profileId == _active && _store != null) return;
        final row = _row(profileId);
        await _verify(row, pin);
        final root = _root(profileId);
        if (!root.dbFile.existsSync()) throw StateError('账户数据库缺失，未创建空库。');
        final previous = _active;
        final opened = Store.openRoot(root);
        try {
          await _detach();
          _active = profileId;
          row['last_used_at'] = _now;
          _save();
          _store = opened;
        } catch (_) {
          opened.close();
          _active = previous;
          rethrow;
        } finally {
          transitioning = false;
          notifyListeners();
        }
      });

  Future<void> setActivePin(String newPin, {String? previous}) =>
      _exclusive(() async {
        if (_store == null) {
          throw StateError('请先解锁当前账户。');
        }
        final trimmed = newPin.trim();
        final row = _row(_active!);
        await _verify(row, previous);
        final original = Map<String, dynamic>.of(row);
        if (trimmed.isEmpty) {
          row.remove('pin_hash');
          row.remove('pin_salt');
        } else {
          if (trimmed.length < 4 || newPin.length > 128) {
            throw StateError('请输入 4 至 128 位 PIN。');
          }
          final salt = randomBytes(16);
          final digest = await deriveKeyBytes(trimmed, salt);
          row['pin_hash'] = base64Encode(digest);
          row['pin_salt'] = base64Encode(salt);
        }
        try {
          _save();
        } catch (_) {
          _profiles[_active!] = original;
          rethrow;
        }
        notifyListeners();
      });

  @override
  Future<void> lockActiveProfile() => _exclusive(() async {
    if (!activeProfile().hasPin) throw StateError('请先设置 PIN。');
    try {
      await _detach();
    } finally {
      transitioning = false;
      notifyListeners();
    }
  });
  @override
  Future<void> renameProfile(String profileId, String newName) =>
      _exclusive(() async {
        final row = _row(profileId);
        final old = row['display_name'];
        row['display_name'] = _name(newName);
        try {
          _save();
        } catch (_) {
          row['display_name'] = old;
          rethrow;
        }
        notifyListeners();
      });
  @override
  Future<void> deleteProfile(String profileId, {String? pin}) =>
      _exclusive(() async {
        if (_active == profileId) throw StateError('请先切换到另一个账户。');
        final row = _row(profileId);
        await _verify(row, pin);
        final root = _root(profileId);
        await _removeSecrets(root);
        _profiles.remove(profileId);
        try {
          _save();
        } catch (_) {
          _profiles[profileId] = row;
          rethrow;
        }
        if (root.rootDir.existsSync()) root.rootDir.deleteSync(recursive: true);
        notifyListeners();
      });
  @override
  void dispose() {
    _store?.close();
    _store = null;
    super.dispose();
  }
}
