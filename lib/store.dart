import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'contracts/m1_chat_contract.dart';
import 'contracts/m3_workshop_contract.dart';
import 'data_root.dart';
import 'memory_candidate.dart';
import 'reply_text.dart';
import 'rp_card_codec.dart';
import 'rp_variables.dart';
import 'rp_worldbook.dart';
import 'local_files.dart';
import 'bridge.dart';
part 'device_runtime.dart';
part 'local_tasks.dart';
part 'insights.dart';
part 'tool_runtime.dart';
part 'outbox.dart';
part 'conversation.dart';
part 'proactive.dart';
part 'rp_store.dart';

typedef Record = Map<String, Object?>;
typedef Turn = ({int sessionId, int userId, int assistantId});

const maxPersonaNameLength = 40;
const maxPersonaDescriptionLength = 20000;
const _legacyPersonaLabels = {
  'personality': '性格',
  'style': '说话风格',
  'gender': '性别',
  'age': '年龄',
  'appearance': '外貌描述',
  'background': '背景',
  'relationship': '你们的关系',
  'partnerTitle': '你怎么称呼伙伴',
  'userTitle': '伙伴怎么称呼你',
  'language': '语言',
  'emoji': 'Emoji 习惯',
  'greeting': '开场白',
  'examples': '示例对话',
};
const memoryTypes = ['基本信息', '喜好／雷点', '共同经历', '关系里程碑', '重要语句'];
Map<String, String> persona(Record partner) =>
    Map<String, String>.from(jsonDecode(partner['persona'] as String) as Map);

String personaDescription(Map<String, String> profile) {
  if (profile['description'] case final description?) return description;
  final lines = <String>[];
  for (final entry in _legacyPersonaLabels.entries) {
    final value = profile[entry.key];
    if (value == null || value.isEmpty) continue;
    // Indent legacy greeting continuations so they still open a new session.
    final text = entry.key == 'greeting'
        ? value.replaceAll(RegExp(r'\r?\n'), '\n  ')
        : value;
    lines.add('${entry.value}：$text');
  }
  return lines.join('\n');
}

String? _personaGreeting(Map<String, String> profile) {
  if (profile['description'] case final description?) {
    final opening =
        RegExp(
              r'^开场白[ \t]*[：:][ \t]*([^\r\n]*(?:\r?\n {2}[^\r\n]*)*)',
              multiLine: true,
            )
            .firstMatch(description)
            ?.group(1)
            ?.replaceAll(RegExp(r'\r?\n {2}'), '\n')
            .trim();
    return opening == null || opening.isEmpty ? null : opening;
  }
  return profile['greeting'];
}

String newReference() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(18, (_) => random.nextInt(256)));
}

class MemoryConflict implements Exception {
  MemoryConflict(this.existing);
  final Record existing;
}

/// Thrown when opening a database created by a newer app schema version.
/// Subclasses [StateError] to preserve existing callers while allowing M4
/// rollback conflict recovery to inspect exact schema versions.
class NewerSchemaException extends StateError {
  NewerSchemaException(this.detectedVersion, this.maxSupportedVersion)
    : super('数据库需要更高版本的应用（库 v$detectedVersion > 当前支持 v$maxSupportedVersion）。');

  final int detectedVersion;
  final int maxSupportedVersion;
}

class Store implements M1ChatOperations, M1AppearanceRepository {
  Store._(this.dataRoot, this._db);
  final DataRoot dataRoot;
  Directory get directory => dataRoot.rootDir;
  final Database _db;
  static const schemaVersion = 15;

  // Keep old transcripts intact while showing and searching only visible text.
  static const _chatMessages = """(
    SELECT id, session_id, turn_id, role, state, error, created, selected_version, edited_at,
      CASE WHEN role='assistant' AND instr(body,'<')>0 AND (instr(upper(body),'DSML')>0 OR instr(lower(body),'state_patch')>0)
        THEN visible_reply(body) ELSE body END AS body
    FROM messages
  )""";

  static Store open(Directory directory) => openRoot(DataRoot(directory));

  static Store openRoot(DataRoot root) {
    root.rootDir.createSync(recursive: true);
    final db = sqlite3.open(root.dbFile.path);
    final store = Store._(root, db);
    try {
      db.createFunction(
        functionName: 'visible_reply',
        argumentCount: const AllowedArgumentCount(1),
        deterministic: true,
        function: (args) => ReplyText.history(args.single as String),
      );
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 3000');
      db.execute('PRAGMA secure_delete = ON');
      final version =
          db.select('PRAGMA user_version').single.values.single as int;
      if (version > schemaVersion) {
        throw NewerSchemaException(version, schemaVersion);
      }
      if (version < schemaVersion) {
        if (version > 0) {
          root.backupsDir.createSync(recursive: true);
          final backup = p.join(
            root.backupsDir.path,
            'companion-v$version-${DateTime.now().microsecondsSinceEpoch}.sqlite3.bak',
          );
          db.execute('VACUUM INTO ?', [backup]);
        }
        store._transaction(() {
          if (version == 0) db.execute(_initialSchema);
          if (version < 2) {
            db.execute('''
              ALTER TABLE partners ADD COLUMN memory_isolated INTEGER NOT NULL
                DEFAULT 1 CHECK(memory_isolated IN (0, 1))
            ''');
          }
          if (version < 3) {
            db.execute(_providerSchema);
            if (db.select('PRAGMA foreign_key_check').isNotEmpty) {
              throw StateError('模型绑定迁移校验失败。');
            }
          }
          if (version < 4) db.execute(_sharedSchema);
          if (version < 5) db.execute(_insightSchema);
          if (version < 6) {
            db.execute(_toolSchema);
            db.execute(_outboxSchema);
          }
          if (version < 7) db.execute(_localSchema);
          if (version < 8) db.execute(_proactiveSchema);
          if (version < 9) db.execute(_deviceSchema);
          if (version < 10) {
            // Older versions represented untouched switches by missing rows.
            if (version < 6 ||
                version >= 7 &&
                    db
                        .select('SELECT 1 FROM tool_permissions LIMIT 1')
                        .isEmpty) {
              db.execute('UPDATE tool_global_settings SET enabled=1');
            }
            for (final c in Capability.values) {
              db.execute(
                'INSERT OR IGNORE INTO tool_permissions(capability,enabled) VALUES(?,1)',
                [c.name],
              );
            }
          }
          if (version < 11) _upgradeConversation(db);
          if (version < 12 &&
              !db
                  .select('PRAGMA table_info(messages)')
                  .any((c) => c['name'] == 'edited_at')) {
            db.execute('ALTER TABLE messages ADD COLUMN edited_at INTEGER');
          }
          if (version < 13) _upgradeRpWorkshop(db);
          if (version < 14) _upgradeRpVariables(db);
          if (version < 15 &&
              !db
                  .select('PRAGMA table_info(sessions)')
                  .any((c) => c['name'] == 'custom_title')) {
            db.execute('ALTER TABLE sessions ADD COLUMN custom_title TEXT');
          }
          db.execute('PRAGMA user_version = $schemaVersion');
        });
      }
      db.execute(
        "UPDATE messages SET state = 'interrupted', error = '应用关闭，请重试。' WHERE state = 'streaming'",
      );
      db.execute(
        "UPDATE tool_runs SET decision='已取消',reason='上次运行中断',finished=? WHERE finished IS NULL",
        [store._now],
      );
      db.execute(
        "UPDATE action_approvals SET status='已失效' WHERE status='等待批准'",
      );
      db.execute(
        'UPDATE drafts SET paused=1 WHERE session_id IN (SELECT session_id FROM outbox)',
      );
      return store;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  late final tools = ToolRuntime(this);
  bool _closed = false;
  bool _readOnlyBarrier = false;

  /// True while the global update install barrier has locked SQLite writes.
  bool get isReadOnlyBarrierActive => _readOnlyBarrier;

  /// Enforces an engine-level SQLite read-only barrier (`PRAGMA query_only`)
  /// so no native UI path can mutate the database while update backups run.
  void setReadOnlyBarrier(bool locked) {
    if (_closed) return;
    _db.execute(locked ? 'PRAGMA query_only = ON' : 'PRAGMA query_only = OFF');
    _readOnlyBarrier = locked;
  }

  void snapshot(File destination) {
    if (destination.existsSync()) throw StateError('备份目标已存在。');
    if (_readOnlyBarrier) {
      final ro = sqlite3.open(dataRoot.dbFile.path, mode: OpenMode.readOnly);
      try {
        ro.execute("VACUUM INTO '${destination.path.replaceAll("'", "''")}'");
      } finally {
        ro.close();
      }
      return;
    }
    _db.execute('VACUUM INTO ?', [destination.path]);
  }

  void close() {
    tools.cancel();
    _closed = true;
    _db.close();
  }

  // v2 gave each model a different reference, even for the same account.
  Future<void> groupLegacyProviders(
    Future<String?> Function(String) read,
  ) async {
    final rows = _db.select('''
      SELECT id, base, secret_ref FROM api_providers WHERE kind='legacy'
      AND base IN (SELECT base FROM api_providers WHERE kind='legacy'
        GROUP BY base HAVING COUNT(*) > 1) ORDER BY id
    ''');
    final groups = <(String, String), int>{};
    final aliases = <int, int>{};
    for (final row in rows) {
      final id = row['id'] as int;
      try {
        final key = await read(row['secret_ref'] as String);
        if (key == null || key.isEmpty) continue;
        final first = groups.putIfAbsent((
          row['base'] as String,
          key,
        ), () => id);
        if (id != first) aliases[id] = first;
      } catch (_) {
        // If a key is unavailable, preserve its independent reference.
        continue;
      }
    }
    if (aliases.isEmpty) return;
    _transaction(() {
      for (final pair in aliases.entries) {
        final from = catalog(pair.key).single;
        final match = catalog(pair.value)
            .where((m) => m['model'] == from['model'])
            .firstOrNull;
        if (match == null) {
          _db.execute('UPDATE provider_models SET provider_id=? WHERE id=?', [
            pair.value,
            from['id'],
          ]);
        } else {
          if (match['window'] != from['window']) continue;
          _db.execute(
            'UPDATE partner_model_bindings SET model_id=? WHERE model_id=?',
            [match['id'], from['id']],
          );
        }
        deleteProvider(pair.key);
      }
    });
  }

  // Keep the OS caption until the native runner supports contrast-aware tinting.
  @override
  bool get supportsNativeCaptionTint => false;

  @override
  AppearancePrefs loadAppearance() {
    final values = {
      for (final row in _db.select(
        "SELECT name,value FROM app_preferences WHERE name GLOB 'ui_*'",
      ))
        row['name'] as String: row['value'] as int,
    };
    return AppearancePrefs.defaults.copyWith(
      bubbleOpacityPercent: values['ui_bubble_opacity'],
      fontScalePercent: values['ui_font_scale'],
      roleplayItalic: values['ui_roleplay_italic'] != 0,
    );
  }

  @override
  void saveAppearance(AppearancePrefs prefs) => _transaction(() {
    final safe = AppearancePrefs.defaults.copyWith(
      bubbleOpacityPercent: prefs.bubbleOpacityPercent,
      fontScalePercent: prefs.fontScalePercent,
      roleplayItalic: prefs.roleplayItalic,
    );
    for (final e in {
      'ui_bubble_opacity': safe.bubbleOpacityPercent,
      'ui_font_scale': safe.fontScalePercent,
      'ui_roleplay_italic': safe.roleplayItalic ? 1 : 0,
    }.entries) {
      _db.execute(
        'INSERT OR REPLACE INTO app_preferences(name,value) VALUES(?,?)',
        [e.key, e.value],
      );
    }
  });

  @override
  AppearancePrefs resetAppearance() {
    _db.execute(
      """DELETE FROM app_preferences WHERE name IN
        ('ui_bubble_opacity','ui_font_scale','ui_roleplay_italic','ui_native_caption')""",
    );
    return AppearancePrefs.defaults;
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;
  T _transaction<T>(T Function() run) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final value = run();
      _db.execute('COMMIT');
      return value;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  List<Record> partners() => _db.select('''
    SELECT p.*, recent.body AS recent_text, recent.session_id AS recent_session FROM partner_profiles p
    LEFT JOIN messages recent ON recent.id = (
      SELECT m.id FROM messages m JOIN sessions s ON s.id = m.session_id
      WHERE s.partner_id = p.id AND (m.role='user' OR m.turn_id<0) ORDER BY m.id DESC LIMIT 1
    )
    ORDER BY COALESCE(recent.created, p.updated) DESC, p.id DESC
  ''');
  Record? partner(int id) => _db.select(
    'SELECT * FROM partner_profiles WHERE id = ?',
    [id],
  ).firstOrNull;
  List<Record> providers() => _db.select('''
    SELECT p.*, COUNT(m.id) AS total, COALESCE(SUM(m.enabled),0) AS active,
      (SELECT COUNT(*) FROM partner_model_bindings b JOIN provider_models pm ON b.model_id=pm.id
        WHERE pm.provider_id=p.id) AS partners
    FROM api_providers p LEFT JOIN provider_models m ON m.provider_id=p.id
    GROUP BY p.id ORDER BY p.name,p.id
  ''');

  List<Record> catalog(int providerId) => _db.select(
    'SELECT * FROM provider_models WHERE provider_id=? ORDER BY enabled DESC, model',
    [providerId],
  );

  Record? model(int id) => _db
      .select(
        '''
    SELECT m.id, m.provider_id, m.model, m.window, m.capabilities, p.name, p.base, p.secret_ref
    FROM provider_models m JOIN api_providers p ON p.id=m.provider_id
    WHERE m.id=? AND p.enabled=1 AND m.enabled=1
  ''',
        [id],
      )
      .firstOrNull;

  int saveProvider({
    int? id,
    required String name,
    required String kind,
    required String base,
    required String reference,
    required bool enabled,
    required Iterable<CatalogModel> models,
    int? checkedAt,
  }) => _transaction(() {
    tools.cancel();
    if (name.trim().isEmpty || reference.isEmpty || base.isEmpty) {
      throw ArgumentError('供应商信息不完整');
    }
    final row = [
      name.trim(),
      kind,
      base,
      reference,
      enabled ? 1 : 0,
      checkedAt,
    ];
    if (id == null) {
      _db.execute(
        'INSERT INTO api_providers(name,kind,base,secret_ref,enabled,checked_at) VALUES (?,?,?,?,?,?)',
        row,
      );
    } else {
      _db.execute(
        'UPDATE api_providers SET name=?,kind=?,base=?,secret_ref=?,enabled=?,checked_at=? WHERE id=?',
        [...row, id],
      );
      if (_db.updatedRows == 0) throw StateError('供应商不存在');
    }
    final providerId = id ?? _db.lastInsertRowId;
    for (final m in models) {
      if (m.id.trim().isEmpty || m.id.length > 160) {
        throw ArgumentError('模型 ID 无效');
      }
      _db.execute(
        '''
        INSERT INTO provider_models(provider_id,model,display_name,window,enabled,source,capabilities,fetched_at)
        VALUES (?,?,?,?,?,?,?,?)
        ON CONFLICT(provider_id,model) DO UPDATE SET display_name=excluded.display_name,
          window=excluded.window, enabled=excluded.enabled, source=excluded.source,
          capabilities=excluded.capabilities, fetched_at=excluded.fetched_at
      ''',
        [
          providerId,
          m.id,
          m.name,
          m.window,
          m.enabled ? 1 : 0,
          m.source,
          jsonEncode(m.capabilities),
          m.fetchedAt,
        ],
      );
    }
    return providerId;
  });

  void deleteProvider(int id) =>
      _db.execute('DELETE FROM api_providers WHERE id=?', [id]);

  void assignModel(int id, int? modelId) {
    tools.cancel();
    if (modelId == null) {
      _db.execute('DELETE FROM partner_model_bindings WHERE partner_id=?', [
        id,
      ]);
      return;
    }
    if (model(modelId) == null) throw StateError('供应商或模型未启用');
    _db.execute(
      '''
      INSERT INTO partner_model_bindings(partner_id,model_id,updated_at) VALUES (?,?,?)
      ON CONFLICT(partner_id) DO UPDATE SET model_id=excluded.model_id,updated_at=excluded.updated_at
    ''',
      [id, modelId, _now],
    );
  }

  File avatarFile(String path) =>
      File(p.join(dataRoot.avatarsDir.path, p.basename(path)));

  void _deleteAvatar(String? path) {
    if (path == null) return;
    try {
      final file = avatarFile(path);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Committed database changes must survive a locked avatar file.
    }
  }

  int savePartner(
    int? id,
    Map<String, String> values, {
    Uint8List? avatar,
    bool removeAvatar = false,
  }) {
    final name = values['name']?.trim() ?? '';
    final description = personaDescription(values);
    if (name.isEmpty ||
        name.length > maxPersonaNameLength ||
        description.trim().isEmpty ||
        description.length > maxPersonaDescriptionLength) {
      throw ArgumentError('请检查伙伴名称和人设描述。');
    }
    final before = id == null ? null : partner(id);
    if (id != null && before == null) throw StateError('伙伴已删除。');
    final oldAvatar = before?['avatar'] as String?;
    var path = removeAvatar ? null : oldAvatar;
    try {
      if (avatar != null) {
        if (avatar.length > 10 * 1024 * 1024 || avatar.isEmpty) {
          throw ArgumentError('头像文件大小有误。');
        }
        path = '${newReference()}.image';
        final file = avatarFile(path);
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(avatar, flush: true);
      }
      final fields = {'name': name, 'description': description};
      final columns = [name, jsonEncode(fields), path, _now];
      if (id == null) {
        _db.execute(
          'INSERT INTO partners(name, persona, avatar, updated) VALUES (?, ?, ?, ?)',
          columns,
        );
        id = _db.lastInsertRowId;
      } else {
        _db.execute(
          'UPDATE partners SET name = ?, persona = ?, avatar = ?, updated = ? WHERE id = ?',
          [...columns, id],
        );
      }
    } catch (_) {
      if (path != oldAvatar) _deleteAvatar(path);
      rethrow;
    }
    if (path != oldAvatar) _deleteAvatar(oldAvatar);
    return id;
  }

  ({int sessions, int memories}) deletionCounts(int id) {
    final row = _db
        .select(
          '''
      SELECT
        (SELECT COUNT(*) FROM sessions WHERE partner_id = ?) AS sessions,
        (SELECT COUNT(*) FROM memories WHERE partner_id = ?) AS memories
    ''',
          [id, id],
        )
        .single;
    return (sessions: row['sessions'] as int, memories: row['memories'] as int);
  }

  void deletePartner(int id, {bool cancelTools = true}) {
    if (cancelTools) tools.cancel();
    final avatar = _transaction(() {
      final path = partner(id)?['avatar'] as String?;
      _db.execute('DELETE FROM app_preferences WHERE name = ?', [
        'pre_chat_only_blocked_$id',
      ]);
      _db.execute('DELETE FROM partners WHERE id = ?', [id]);
      return path;
    });
    _deleteAvatar(avatar);
  }

  List<Record> recentChats() => _db.select("""
    SELECT s.id,s.partner_id,p.name,MAX(m.created) AS last_activity,
      COALESCE(s.custom_title, (SELECT u.body FROM messages u WHERE u.session_id=s.id AND (u.role='user' OR u.turn_id<0) ORDER BY u.id LIMIT 1)) AS title
    FROM sessions s JOIN partners p ON s.partner_id=p.id JOIN messages m ON m.session_id=s.id
    GROUP BY s.id ORDER BY last_activity DESC,s.id DESC LIMIT 50""");
  List<Record> sessions(int partnerId) => _db.select(
    '''
    SELECT s.*, COALESCE(s.custom_title, (SELECT substr(body, 1, 100) FROM messages WHERE session_id = s.id AND role = 'user' ORDER BY id LIMIT 1)) AS title,
      COALESCE((SELECT created FROM messages WHERE session_id = s.id ORDER BY id DESC LIMIT 1), s.created) AS last_activity
    FROM sessions s WHERE partner_id = ?
    ORDER BY last_activity DESC, s.id DESC
  ''',
    [partnerId],
  );

  int newSession(int partnerId) => _transaction(() {
    final row = partner(partnerId);
    if (row == null) throw StateError('伙伴已删除。');
    final now = _now;
    _db.execute('INSERT INTO sessions(partner_id, created) VALUES (?, ?)', [
      partnerId,
      now,
    ]);
    final id = _db.lastInsertRowId;
    final greeting = _personaGreeting(persona(row));
    if (greeting != null) {
      _db.execute(
        "INSERT INTO messages(session_id, turn_id, role, body, state, created) VALUES (?, 0, 'assistant', ?, 'complete', ?)",
        [id, greeting, now],
      );
    }
    return id;
  });

  @override
  MessageImpact deleteImpact(int partnerId, int sessionId, int messageId) =>
      _impact(partnerId, sessionId, messageId, MessageImpactKind.deleteMessage);

  @override
  MessageImpact editTurnImpact(
    int partnerId,
    int sessionId,
    int userMessageId,
  ) => _impact(partnerId, sessionId, userMessageId, MessageImpactKind.editTurn);

  @override
  bool canEditTurn(int partnerId, int sessionId, int userMessageId) =>
      _editableReply(partnerId, sessionId, userMessageId) != null;

  @override
  void deleteMessage(
    int partnerId,
    int sessionId,
    int messageId, {
    required MessageImpact expectedImpact,
    PlanResolution? linkedPlanAction,
  }) => _transaction(() {
    _confirmChange(
      partnerId,
      sessionId,
      messageId,
      MessageImpactKind.deleteMessage,
      expectedImpact,
      linkedPlanAction,
    );
    _db.execute('DELETE FROM messages WHERE session_id=? AND id=?', [
      sessionId,
      messageId,
    ]);
    invalidateInsights(partnerId);
  });

  @override
  void commitEditedTurn(
    int partnerId,
    int sessionId,
    int userMessageId, {
    required MessageImpact expectedImpact,
    required String newUserBody,
    required String newAssistantBody,
    required int? actualModelId,
    PlanResolution? linkedPlanAction,
  }) => _transaction(() {
    final body = newUserBody.trim();
    if (body.isEmpty ||
        body.length > 20000 ||
        newAssistantBody.trim().isEmpty) {
      throw ArgumentError('提问或回复无效。');
    }
    final reply = _confirmChange(
      partnerId,
      sessionId,
      userMessageId,
      MessageImpactKind.editTurn,
      expectedImpact,
      linkedPlanAction,
    )!;
    final ids = [userMessageId, reply];
    _db.execute('DELETE FROM message_revisions WHERE message_id=?', [reply]);
    _db.execute('UPDATE messages SET body=?,edited_at=? WHERE id=?', [
      body,
      _now,
      userMessageId,
    ]);
    _db.execute(
      'UPDATE messages SET body=?,selected_version=1,reply_model=? WHERE id=?',
      [newAssistantBody, actualModelId, reply],
    );
    // The row IDs survive an edit. Detach references to the original text.
    for (final table in ['drafts', 'outbox']) {
      _db.execute(
        'UPDATE $table SET quote_message_id=NULL,quote_excerpt=NULL WHERE quote_message_id IN (?,?)',
        ids,
      );
    }
    _db.execute(
      "UPDATE message_quotes SET quoted_message_id=NULL,excerpt='' WHERE quoted_message_id IN (?,?)",
      ids,
    );
    _db.execute('DELETE FROM memory_writes WHERE operation IN (?,?)', ids);
    _db.execute(
      'UPDATE memories SET source_id=NULL WHERE source_id IN (?,?)',
      ids,
    );
    _db.execute(
      'UPDATE memory_events SET message_id=NULL WHERE message_id IN (?,?)',
      ids,
    );
    _db.execute(
      'UPDATE shared_memories SET source_message_id=NULL WHERE source_message_id IN (?,?)',
      ids,
    );
    if (isRpSession(sessionId)) {
      final tRow = _db.select('SELECT turn_id FROM messages WHERE id=?', [
        reply,
      ]).firstOrNull;
      final turnId = (tRow?['turn_id'] as int?) ?? reply;
      _reapplyRpTurnVariablesInTx(
        sessionId: sessionId,
        turnId: turnId,
        rawReply: newAssistantBody,
      );
    }
    invalidateInsights(partnerId);
  });

  void deleteSession(int partnerId, int sessionId) {
    _db.execute('DELETE FROM sessions WHERE partner_id = ? AND id = ?', [
      partnerId,
      sessionId,
    ]);
  }

  bool ownsSession(int partnerId, int sessionId) =>
      _ownsSession(partnerId, sessionId);

  void renameSession(int partnerId, int sessionId, String title) {
    final trimmed = title.trim();
    if (trimmed.length > 100 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(trimmed)) {
      throw ArgumentError('会话名称最多 100 字，不能包含控制字符。');
    }
    if (!_ownsSession(partnerId, sessionId)) {
      throw StateError('会话不存在。');
    }
    _db.execute(
      'UPDATE sessions SET custom_title=? WHERE partner_id=? AND id=?',
      [trimmed.isEmpty ? null : trimmed, partnerId, sessionId],
    );
  }

  bool _ownsSession(int partnerId, int sessionId) => _db.select(
    'SELECT id FROM sessions WHERE partner_id = ? AND id = ?',
    [partnerId, sessionId],
  ).isNotEmpty;

  List<Record> messages(
    int partnerId,
    int sessionId, {
    int? before,
    int? from,
    int limit = 60,
  }) {
    final rows = _db.select(
      '''
      SELECT m.*,q.message_id AS has_quote,src.id AS quote_id,CASE WHEN src.id IS NOT NULL THEN q.excerpt END AS quote_excerpt,
        CASE WHEN m.selected_version IS NOT NULL THEN max(1,(SELECT count(*) FROM message_revisions WHERE message_id=m.id)) END AS versions,
        NOT EXISTS(SELECT 1 FROM messages newer WHERE newer.session_id=m.session_id AND newer.id>m.id) AS latest,
        original.id AS operation_id,
        (SELECT id FROM contact_rules WHERE source=original.id AND session_id=s.id AND state IN ('on','pending','paused')) AS contact_rule,
        (SELECT count(*) FROM memory_writes w JOIN memories saved ON w.memory_id=saved.id
         WHERE w.operation=original.id AND saved.partner_id=s.partner_id AND saved.state='confirmed') AS saved_count,
        (SELECT reason FROM contact_inbox WHERE message_id=m.id) AS proactive, (SELECT group_concat(t.label || ' · ' || r.decision, char(10)) FROM task_sources t JOIN tool_runs r ON r.id=t.run_id WHERE t.message_id=m.id) AS tool_source, original.body AS turn_input, EXISTS(SELECT 1 FROM queued_turns q WHERE q.message_id=m.id) AS queued FROM $_chatMessages m
      JOIN sessions s ON s.id = m.session_id
      LEFT JOIN message_quotes q ON q.message_id=m.id
      LEFT JOIN messages src ON src.id=q.quoted_message_id AND src.session_id=s.id
      LEFT JOIN messages original ON m.role = 'assistant' AND original.session_id = m.session_id
        AND original.turn_id = m.turn_id AND original.role = 'user'
      WHERE s.partner_id = ? AND s.id = ?
        ${before == null ? '' : 'AND m.id < ?'}
        ${from == null ? '' : 'AND m.id >= ?'}
      ORDER BY m.id ${from == null ? 'DESC' : 'ASC'} LIMIT ?
    ''',
      [partnerId, sessionId, ?before, ?from, limit],
    );
    return from == null ? rows.reversed.toList() : rows;
  }

  /// Loads a bounded window of messages centered around [messageId] in
  /// [sessionId], or returns `null` if [messageId] does not exist (deleted).
  List<Record>? messagesAround(
    int partnerId,
    int sessionId,
    int messageId, {
    int radius = 50,
  }) {
    final exists = _db.select(
      '''
      SELECT m.id FROM messages m
      JOIN sessions s ON s.id = m.session_id
      WHERE s.partner_id = ? AND s.id = ? AND m.id = ?
      LIMIT 1
      ''',
      [partnerId, sessionId, messageId],
    );
    if (exists.isEmpty) return null;
    final safeRadius = radius.clamp(5, 100);
    final upTo = messages(
      partnerId,
      sessionId,
      before: messageId + 1,
      limit: safeRadius + 1,
    );
    final after = messages(
      partnerId,
      sessionId,
      from: messageId + 1,
      limit: safeRadius,
    );
    return [...upTo, ...after];
  }

  ({List<Record> hits, int? next}) searchMessages(
    int partnerId,
    String query, {
    int? sessionId,
    String? role,
    int? before,
    int limit = 30,
  }) {
    final keyword = query.trim();
    if (keyword.isEmpty || limit <= 0) return (hits: [], next: null);
    final rows = _db.select(
      '''
      WITH hits AS (
        SELECT m.id, m.session_id, m.role, m.created, m.body, length(?) AS query_length,
          instr(lower(m.body), lower(?)) AS match_at
        FROM $_chatMessages m JOIN sessions s ON s.id = m.session_id
        WHERE s.partner_id = ?
          ${sessionId == null ? '' : 'AND s.id = ?'}
          ${role == null ? '' : 'AND m.role = ?'}
          ${before == null ? '' : 'AND m.id < ?'}
          AND match_at > 0
        ORDER BY m.id DESC LIMIT ?
      )
      SELECT id, session_id, role, created,
        COALESCE((SELECT custom_title FROM sessions WHERE id = hits.session_id),
          (SELECT substr(body, 1, 80) FROM messages
          WHERE session_id = hits.session_id AND role = 'user' ORDER BY id LIMIT 1)) AS title,
        CASE WHEN match_at > 23 THEN '…' ELSE '' END ||
          substr(body, max(1, match_at - 22), min(22, match_at - 1)) AS before_match,
        substr(body, match_at, query_length) AS matched,
        substr(body, match_at + query_length, 46) ||
          CASE WHEN length(body) >= match_at + query_length + 46 THEN '…' ELSE '' END AS after_match
      FROM hits ORDER BY id DESC
      ''',
      [keyword, keyword, partnerId, ?sessionId, ?role, ?before, limit + 1],
    );
    if (rows.length <= limit) return (hits: rows, next: null);
    final hits = rows.take(limit).toList();
    return (hits: hits, next: hits.last['id'] as int);
  }

  Turn beginTurn(int partnerId, int sessionId, String text, {int? queuedId}) =>
      _transaction(() => _beginTurn(partnerId, sessionId, text, queuedId));
  Turn _beginTurn(
    int partnerId,
    int sessionId,
    String text,
    int? queuedId, {
    bool stage = true,
  }) {
    final body = text.trim();
    if (body.isEmpty || body.length > 20000) {
      throw ArgumentError('请输入 1 至 20000 个字符。');
    }
    if (!_ownsSession(partnerId, sessionId)) throw StateError('会话已删除。');
    if (_db.select(
      "SELECT id FROM messages WHERE session_id = ? AND state = 'streaming'",
      [sessionId],
    ).isNotEmpty) {
      throw StateError('当前会话已有回复正在生成。');
    }
    final queued = queuedId == null
        ? null
        : _dequeue(sessionId, queuedId, body);
    final now = _now;
    final next = _db.select(
      'SELECT COALESCE(MAX(turn_id), 0) + 1 AS next FROM messages WHERE session_id = ?',
      [sessionId],
    ).single['next'];
    _db.execute(
      "INSERT INTO messages(session_id, turn_id, role, body, state, created) VALUES (?, ?, 'user', ?, 'complete', ?)",
      [sessionId, next, body, now],
    );
    final userId = _db.lastInsertRowId;
    _attachQuote(sessionId, userId, queued);
    final rpTurn = isRpSession(sessionId);
    if (!rpTurn) {
      _observeFollow(partnerId, sessionId, body, userId);
    }
    _db.execute(
      "INSERT INTO messages(session_id, turn_id, role, body, state, created) VALUES (?, ?, 'assistant', '', 'streaming', ?)",
      [sessionId, next, now],
    );
    final result = (
      sessionId: sessionId,
      userId: userId,
      assistantId: _db.lastInsertRowId,
    );
    if (queuedId != null) {
      _db.execute('INSERT INTO queued_turns VALUES(?)', [result.assistantId]);
    }
    if (!stage ||
        rpTurn ||
        _clauseBreak.hasMatch(body) ||
        _unsafeMemory.hasMatch(body) ||
        _fleetingMood.hasMatch(body) ||
        _uncertainClaim.hasMatch(body)) {
      return result;
    }
    final requested = RegExp(r'^记住\s*[:：]\s*([\s\S]+)$')
        .firstMatch(body)
        ?.group(1)
        ?.trim();
    if (credentialText.hasMatch(body) || skipLearning.hasMatch(body)) {
      return result;
    }
    // Multi-fact turns are split only after a successful reply.
    if (RegExp(r'[。！？!?；;\r\n]\s*[^。！？!?；;\s]').hasMatch(body)) return result;
    if (requested != null && requested.isNotEmpty && requested.length <= 4000) {
      _markPrivate(_candidate(partnerId, userId, requested), userId);
    } else if (suggestMemory(body) case final fact?) {
      final key = _normal(fact.body);
      if (!_db
          .select('SELECT body FROM memories WHERE partner_id = ? AND type=?', [
            partnerId,
            fact.type,
          ])
          .any((m) => _normal(m['body'] as String) == key)) {
        _markPrivate(
          _candidate(
            partnerId,
            userId,
            fact.body,
            type: fact.type,
            label: fact.label,
          ),
          userId,
        );
      }
    }
    return result;
  }

  Turn retryTurn(int partnerId, int sessionId, int assistantId) =>
      _transaction(() {
        if (!_ownsSession(partnerId, sessionId)) throw StateError('会话已删除。');
        final rows = _db.select(
          '''
      SELECT u.id AS user_id FROM messages a JOIN messages u
        ON u.session_id = a.session_id AND u.turn_id = a.turn_id AND u.role = 'user'
      WHERE a.id = ? AND a.session_id = ? AND a.role = 'assistant'
        AND a.state IN ('failed', 'cancelled', 'interrupted')
    ''',
          [assistantId, sessionId],
        );
        if (rows.isEmpty) throw StateError('这条消息无法重试。');
        _db.execute(
          "UPDATE messages SET state = 'streaming', body = '', error = NULL WHERE id = ?",
          [assistantId],
        );
        return (
          sessionId: sessionId,
          userId: rows.single['user_id'] as int,
          assistantId: assistantId,
        );
      });

  String userText(int partnerId, int sessionId, int id) =>
      _db
              .select(
                '''
    SELECT m.body FROM messages m JOIN sessions s ON s.id = m.session_id
    WHERE s.partner_id = ? AND s.id = ? AND m.id = ? AND m.role = 'user'
  ''',
                [partnerId, sessionId, id],
              )
              .single['body']
          as String;

  void checkpoint(int partnerId, Turn turn, String body) =>
      finish(partnerId, turn, body, 'streaming');

  void finish(
    int partnerId,
    Turn turn,
    String body,
    String state, {
    String? error,
    int? ordinaryModel,
  }) {
    _db.execute(
      '''
      UPDATE messages SET body = ?, state = ?, error = ?, selected_version=?,reply_model=? WHERE id = ? AND session_id = ?
      AND role = 'assistant' AND state = 'streaming' AND
      session_id IN (SELECT id FROM sessions WHERE partner_id = ? AND id = ?)
    ''',
      [
        body,
        state,
        error,
        state == 'complete' && ordinaryModel != null ? 1 : null,
        ordinaryModel,
        turn.assistantId,
        turn.sessionId,
        partnerId,
        turn.sessionId,
      ],
    );
  }

  List<({String user, String assistant})> history(
    int partnerId,
    int sessionId,
    int beforeUser,
  ) {
    final pairs = _db.select(
      '''
      SELECT u.body AS user, a.body AS assistant FROM messages u
      JOIN sessions s ON s.id = u.session_id
      JOIN $_chatMessages a ON a.session_id = u.session_id AND a.turn_id = u.turn_id
      WHERE s.partner_id = ? AND s.id = ? AND u.id < ? AND u.role = 'user'
        AND a.role = 'assistant' AND a.state = 'complete'
      ORDER BY u.id DESC LIMIT 200
    ''',
      [partnerId, sessionId, beforeUser],
    );
    return pairs.reversed
        .map(
          (row) => (
            user: row['user'] as String,
            assistant: row['assistant'] as String,
          ),
        )
        .toList();
  }

  List<Record> memories(
    int partnerId, {
    bool confirmed = false,
    String search = '',
  }) => _db.select(
    '''
      SELECT * FROM memories WHERE partner_id = ? AND (? = 0 OR state = 'confirmed')
        AND (instr(lower(body), lower(?)) > 0 OR instr(lower(label), lower(?)) > 0)
      ORDER BY pinned DESC, updated DESC, id DESC
    ''',
    [partnerId, confirmed ? 1 : 0, search.trim(), search.trim()],
  );

  List<Record> memoriesWithSources(int partnerId) => _db.select(
    '''
      SELECT m.*,
        e.event_day AS event_day,
        e.valid_until AS valid_until,
        coalesce(m.source_id, e.message_id) AS source_message_id,
        CASE
          WHEN msg.id IS NOT NULL AND s.partner_id = m.partner_id THEN msg.session_id
          ELSE NULL
        END AS source_session_id
      FROM memories m
      LEFT JOIN memory_events e ON e.memory_id = m.id
      LEFT JOIN messages msg
        ON msg.id = coalesce(m.source_id, e.message_id) AND msg.state = 'complete'
      LEFT JOIN sessions s ON s.id = msg.session_id
      WHERE m.partner_id = ?
      ORDER BY m.pinned DESC, m.updated DESC, m.id DESC
    ''',
    [partnerId],
  );

  void setMemoryIsolation(int partnerId, bool isolated) {
    _db.execute('UPDATE partners SET memory_isolated = ? WHERE id = ?', [
      isolated ? 1 : 0,
      partnerId,
    ]);
  }

  List<Record> availableMemories(
    int partnerId, {
    bool includePending = false,
    String search = '',
    List<int>? ids,
  }) => _db.select(
    '''
      SELECT m.*,e.kind,e.reason,e.confidence,e.importance,e.automatic,e.domain,e.event_day,e.related,e.valid_until,e.temporal,
        coalesce(m.source_id,e.message_id) AS evidence_id, links.shared_id, links.memory_id AS managed_source, CASE WHEN m.partner_id != viewer.id THEN owner.name END AS shared_from
      FROM memories m
      LEFT JOIN memory_events e ON e.memory_id=m.id
      LEFT JOIN shared_memory_sources links ON links.memory_id=m.id
      JOIN partners owner ON owner.id = m.partner_id
      JOIN partners viewer ON viewer.id = ?
      WHERE (
        (m.partner_id = viewer.id AND (? = 1 OR m.state = 'confirmed'))
        OR (e.memory_id IS NULL AND links.memory_id IS NULL AND viewer.memory_isolated = 0 AND owner.memory_isolated = 0 AND m.state = 'confirmed')
      ) AND (instr(lower(m.body), lower(?)) > 0 OR instr(lower(m.label), lower(?)) > 0)
      ${ids == null ? '' : 'AND m.id IN (${ids.map((_) => '?').join(', ')})'}
      ORDER BY (m.partner_id != viewer.id), m.pinned DESC, m.updated DESC, m.id DESC
    ''',
    [partnerId, includePending ? 1 : 0, search.trim(), search.trim(), ...?ids],
  );

  bool get sharedInjection =>
      _db
          .select(
            'SELECT inject_enabled FROM shared_memory_settings WHERE id=1',
          )
          .single['inject_enabled'] ==
      1;

  void setSharedInjection(bool enabled) => _db.execute(
    'UPDATE shared_memory_settings SET inject_enabled=? WHERE id=1',
    [enabled ? 1 : 0],
  );

  List<Record> sharedMemories({String search = '', String? category}) =>
      _db.select(
        '''
    SELECT s.*,p.name AS source_name FROM shared_memories s
    LEFT JOIN partners p ON p.id=s.source_partner_id
    WHERE (? IS NULL OR s.type=?) AND
      (instr(lower(s.body),lower(?))>0 OR instr(lower(s.label),lower(?))>0)
    ORDER BY s.pinned DESC,s.updated DESC,s.id DESC
  ''',
        [category, category, search.trim(), search.trim()],
      );

  /// Returns shared global memories visible to [partnerId] honoring both
  /// `partners.memory_isolated` and `shared_memory_settings.inject_enabled`.
  List<Record> sharedMemoriesForPartner(int partnerId, {List<int>? ids}) =>
      _db.select(
        '''
      SELECT -s.id AS id, s.type,s.label,s.body,s.pinned,s.updated,
        'confirmed' AS state, 'global' AS scope
      FROM shared_memories s
      JOIN partners viewer ON viewer.id=? AND viewer.memory_isolated=0
      JOIN shared_memory_settings cfg ON cfg.id=1 AND cfg.inject_enabled=1
      ${ids == null ? '' : 'WHERE s.id IN (${ids.map((_) => '?').join(',')})'}
    ''',
        [
          partnerId,
          if (ids != null)
            for (final id in ids) -id,
        ],
      );

  // Partner memory IDs are positive. Negative request IDs distinguish shared
  // entries without changing either table's primary keys or the graph layout.
  List<Record> recallMemories(int partnerId, {List<int>? ids}) {
    final local = availableMemories(partnerId, ids: ids).where(
      (m) =>
          m['temporal'] != 'past' &&
          (m['valid_until'] == null || (m['valid_until'] as int) > _now),
    );
    final shared = sharedMemoriesForPartner(partnerId, ids: ids);
    return [...local, ...shared];
  }

  int saveSharedMemory(
    int? id,
    String type,
    String label,
    String body, {
    bool pinned = false,
    int? replaceId,
    int? fromPartner,
    int? fromMemory,
  }) => _transaction(() {
    final tag = label.trim(), text = body.trim();
    if (text.isEmpty ||
        text.length > 4000 ||
        tag.length > 80 ||
        !sharedMemoryTypes.contains(type)) {
      throw ArgumentError('请检查共享记忆的内容、类型和标签。');
    }
    if (id != null && (fromPartner != null || fromMemory != null)) {
      throw ArgumentError('编辑时不能更改来源。');
    }
    if (fromPartner != null && partner(fromPartner)?['memory_isolated'] != 0) {
      throw StateError('该伙伴处于隔离状态，不能写入共享总记忆。');
    }
    int? source;
    if (fromMemory != null) {
      final original = _db
          .select(
            '''
        SELECT coalesce(m.source_id,e.message_id) AS source_id FROM memories m LEFT JOIN memory_events e ON e.memory_id=m.id
        LEFT JOIN shared_memory_sources links ON links.memory_id=m.id
        WHERE m.id=? AND m.partner_id=? AND m.state='confirmed' AND links.shared_id IS NULL
      ''',
            [fromMemory, fromPartner],
          )
          .firstOrNull;
      if (original == null) throw StateError('请选择本伙伴已确认且尚未提升的记忆。');
      source = original['source_id'] as int?;
    }
    if (tag.isNotEmpty) {
      final old = _db.select(
        'SELECT * FROM shared_memories WHERE label=? COLLATE NOCASE AND id!=?',
        [tag, id ?? 0],
      ).firstOrNull;
      if (old != null) {
        if (old['id'] != replaceId) throw MemoryConflict(old);
        deleteSharedMemory(replaceId!);
      }
    }
    final values = [type, tag, text, pinned ? 1 : 0, _now];
    if (id != null) {
      _db.execute(
        'UPDATE shared_memories SET type=?,label=?,body=?,pinned=?,updated=? WHERE id=?',
        [...values, id],
      );
      if (_db.updatedRows == 0) throw StateError('该条共享记忆已删除。');
      return id;
    }
    final origin = fromMemory != null
        ? 'promotion'
        : fromPartner != null
        ? 'chat'
        : 'manual';
    _db.execute(
      '''
      INSERT INTO shared_memories(type,label,body,pinned,updated,created,origin,source_partner_id,source_message_id)
      VALUES (?,?,?,?,?,?,?,?,?)
    ''',
      [...values, _now, origin, fromPartner, source],
    );
    final saved = _db.lastInsertRowId;
    if (fromMemory != null) {
      _db.execute(
        '''INSERT INTO shared_memory_sources(memory_id,shared_id) VALUES(?,?)
        ON CONFLICT(memory_id) DO UPDATE SET shared_id=excluded.shared_id''',
        [fromMemory, saved],
      );
    }
    return saved;
  });

  void deleteSharedMemory(int id) =>
      _db.execute('DELETE FROM shared_memories WHERE id=?', [id]);
  void clearSharedMemories() => _db.execute('DELETE FROM shared_memories');

  Record candidate(int partnerId, int sessionId, int messageId) =>
      _transaction(() {
        if (isRpSession(sessionId)) {
          throw StateError('剧本会话已隔离现实记忆与提醒。');
        }
        final text =
            _db
                    .select(
                      """
          SELECT m.body FROM $_chatMessages m JOIN sessions s ON s.id=m.session_id
          WHERE s.partner_id=? AND s.id=? AND m.id=? AND m.state='complete'
          """,
                      [partnerId, sessionId, messageId],
                    )
                    .firstOrNull?['body']
                as String?;
        if (text == null || text.trim().isEmpty) throw StateError('没有可保存的消息。');
        final id = _candidate(
          partnerId,
          messageId,
          text.substring(0, min(4000, text.length)),
        );
        _markPrivate(id, messageId);
        return availableMemories(
          partnerId,
          includePending: true,
          ids: [id],
        ).single;
      });

  int _candidate(
    int partnerId,
    int messageId,
    String text, {
    String? type,
    String label = '',
  }) {
    final found = _db.select(
      'SELECT id FROM memories WHERE partner_id = ? AND source_id = ?',
      [partnerId, messageId],
    );
    if (found.isNotEmpty) return found.single['id'] as int;
    final now = _now;
    _db.execute(
      "INSERT INTO memories(partner_id, type, label, body, source_id, state, created, updated) VALUES (?, ?, ?, ?, ?, 'pending', ?, ?)",
      [partnerId, type ?? memoryTypes.last, label, text, messageId, now, now],
    );
    return _db.lastInsertRowId;
  }

  int pendingMemoryCount(int partnerId) =>
      _db.select(
            "SELECT COUNT(*) AS count FROM memories WHERE partner_id = ? AND state = 'pending'",
            [partnerId],
          ).single['count']
          as int;

  int? sourceSession(int partnerId, int messageId) =>
      _db
              .select(
                '''
    SELECT s.id FROM sessions s JOIN messages m ON m.session_id = s.id
    WHERE s.partner_id = ? AND m.id = ? AND m.state = 'complete'
  ''',
                [partnerId, messageId],
              )
              .firstOrNull?['id']
          as int?;

  int saveMemory(
    int partnerId,
    int? id,
    String type,
    String label,
    String body, {
    bool confirmed = true,
    bool pinned = false,
    String? eventDay,
    int? validUntil,
    bool clearValidUntil = false,
    int? replaceId,
    bool keepBoth = false,
  }) => _transaction(() {
    final text = body.trim();
    var tag = label.trim();
    if (text.isEmpty ||
        text.length > 4000 ||
        tag.length > 80 ||
        !memoryTypes.contains(type)) {
      throw ArgumentError('请检查记忆的内容、类型和标签。');
    }
    if (id != null &&
        _db.select('SELECT id FROM memories WHERE partner_id = ? AND id = ?', [
          partnerId,
          id,
        ]).isEmpty) {
      throw StateError('记忆已删除。');
    }
    if (confirmed && id != null && !keepBoth) {
      final similar = _db
          .select(
            """
        SELECT old.*,1 AS similar FROM memories incoming
        JOIN memory_events e ON e.memory_id=incoming.id
        JOIN memories old ON old.id=e.related AND old.partner_id=incoming.partner_id
        WHERE incoming.id=? AND incoming.partner_id=? AND incoming.state='pending'
        AND e.reason=? AND old.state='confirmed' AND old.id!=incoming.id AND (old.label='' OR old.label!=incoming.label)
        AND NOT EXISTS (SELECT 1 FROM shared_memory_sources WHERE memory_id=old.id)
      """,
            [id, partnerId, _reviewReason],
          )
          .firstOrNull;
      if (similar != null) {
        if (similar['id'] != replaceId) throw MemoryConflict(similar);
        deleteMemory(partnerId, replaceId!);
      }
    }

    if (confirmed && tag.isNotEmpty && keepBoth) {
      // Confirmed labels are unique within a partner. Keep both records by
      // allocating a distinct label without changing either memory body.
      final base = tag;
      var suffixNumber = 2;
      while (_db.select(
        "SELECT id FROM memories WHERE partner_id=? AND label=? COLLATE NOCASE AND state='confirmed' AND (id!=? OR ? IS NULL)",
        [partnerId, tag, id, id],
      ).isNotEmpty) {
        final suffix = ' (${suffixNumber++})';
        tag =
            '${base.substring(0, min(base.length, 80 - suffix.length))}$suffix';
      }
    }
    if (confirmed && tag.isNotEmpty && !keepBoth) {
      final old = _db
          .select(
            '''
        SELECT * FROM memories WHERE partner_id = ? AND label = ? COLLATE NOCASE
        AND (id != ? OR ? IS NULL) AND state = 'confirmed'
      ''',
            [partnerId, tag, id, id],
          )
          .firstOrNull;
      if (old != null) {
        if (old['id'] != replaceId) throw MemoryConflict(old);
        deleteMemory(partnerId, replaceId!);
      }
    }
    if (id != null) {
      invalidateInsights(partnerId);
      _db.execute(
        '''UPDATE memory_events SET event_day=NULL,reason='手动修订',automatic=0
        WHERE memory_id=? AND EXISTS (SELECT 1 FROM memories WHERE id=? AND body!=?)''',
        [id, id, text],
      );
    }
    final now = _now;
    final values = [
      type,
      tag,
      text,
      confirmed ? 'confirmed' : 'pending',
      pinned ? 1 : 0,
      now,
    ];
    if (id == null) {
      _db.execute(
        'INSERT INTO memories(type, label, body, state, pinned, updated, partner_id, created) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [...values, partnerId, now],
      );
      final saved = _db.lastInsertRowId;
      if (type == '关系里程碑' ||
          type == '共同经历' ||
          eventDay?.isNotEmpty == true ||
          validUntil != null) {
        _db.execute(
          "INSERT INTO memory_events(memory_id,kind,reason,event_day,valid_until,temporal,confidence,importance,automatic,domain) VALUES(?,?,'手动添加',?,?,?,100,90,0,'伙伴叙事')",
          [
            saved,
            type,
            eventDay == '' ? null : eventDay,
            validUntil,
            validUntil != null ? 'temporary' : 'durable',
          ],
        );
      }
      return saved;
    }
    if (eventDay != null || validUntil != null || clearValidUntil) {
      if (type == '关系里程碑' ||
          type == '共同经历' ||
          (eventDay?.isNotEmpty ?? false) ||
          validUntil != null) {
        _db.execute(
          "INSERT OR IGNORE INTO memory_events(memory_id,kind,reason,confidence,importance,automatic,domain) VALUES(?,?,'手动修订',100,90,0,'伙伴叙事')",
          [id, type],
        );
      }
      if (eventDay != null) {
        _db.execute("UPDATE memory_events SET event_day=? WHERE memory_id=?", [
          eventDay.isEmpty ? null : eventDay,
          id,
        ]);
      }
      if (validUntil != null) {
        _db.execute(
          "UPDATE memory_events SET valid_until=?,temporal='temporary' WHERE memory_id=?",
          [validUntil, id],
        );
      } else if (clearValidUntil) {
        _db.execute(
          "UPDATE memory_events SET valid_until=NULL,temporal=CASE WHEN temporal='temporary' THEN 'durable' ELSE temporal END WHERE memory_id=?",
          [id],
        );
      }
    }
    _db.execute(
      'UPDATE memories SET type = ?, label = ?, body = ?, state = ?, pinned = ?, updated = ? WHERE partner_id = ? AND id = ?',
      [...values, partnerId, id],
    );
    return id;
  });

  void pinMemory(int partnerId, int id, bool pinned) {
    _db.execute(
      'UPDATE memories SET pinned = ?, updated = ? WHERE partner_id = ? AND id = ?',
      [pinned ? 1 : 0, _now, partnerId, id],
    );
  }

  void deleteMemory(int partnerId, int id) {
    invalidateInsights(partnerId);
    _db.execute('DELETE FROM memories WHERE partner_id=? AND id=?', [
      partnerId,
      id,
    ]);
  }

  void clearMemories(int partnerId) => _transaction(() {
    invalidateInsights(partnerId);
    _db.execute('DELETE FROM profile_versions WHERE partner_id=?', [partnerId]);
    _db.execute('DELETE FROM memories WHERE partner_id=?', [partnerId]);
  });
}

const _initialSchema = '''
CREATE TABLE models (
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, base TEXT NOT NULL,
  model TEXT NOT NULL, window INTEGER NOT NULL CHECK(window BETWEEN 1024 AND 2000000),
  secret_ref TEXT NOT NULL UNIQUE
);
CREATE TABLE partners (
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, persona TEXT NOT NULL,
  avatar TEXT, model_id INTEGER REFERENCES models(id) ON DELETE SET NULL, updated INTEGER NOT NULL
);
CREATE TABLE sessions (
  id INTEGER PRIMARY KEY AUTOINCREMENT, partner_id INTEGER NOT NULL REFERENCES partners(id) ON DELETE CASCADE,
  created INTEGER NOT NULL
);
CREATE TABLE messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  turn_id INTEGER NOT NULL, role TEXT NOT NULL CHECK(role IN ('user', 'assistant')),
  body TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('streaming', 'complete', 'failed', 'cancelled', 'interrupted')),
  error TEXT, created INTEGER NOT NULL, UNIQUE(session_id, turn_id, role)
);
CREATE TABLE memories (
  id INTEGER PRIMARY KEY AUTOINCREMENT, partner_id INTEGER NOT NULL REFERENCES partners(id) ON DELETE CASCADE,
  type TEXT NOT NULL, label TEXT NOT NULL DEFAULT '', body TEXT NOT NULL,
  source_id INTEGER REFERENCES messages(id) ON DELETE SET NULL,
  state TEXT NOT NULL CHECK(state IN ('pending', 'confirmed')),
  pinned INTEGER NOT NULL DEFAULT 0 CHECK(pinned IN (0, 1)), created INTEGER NOT NULL, updated INTEGER NOT NULL,
  UNIQUE(partner_id, source_id)
);
CREATE UNIQUE INDEX one_stream_per_session ON messages(session_id) WHERE state = 'streaming';
CREATE UNIQUE INDEX unique_confirmed_label ON memories(partner_id, label COLLATE NOCASE)
  WHERE state = 'confirmed' AND label != '';
CREATE INDEX sessions_by_partner ON sessions(partner_id, created, id);
CREATE INDEX messages_by_session ON messages(session_id, id);
CREATE INDEX memories_by_partner ON memories(partner_id, updated, id);
CREATE INDEX memory_source ON memories(source_id);
''';

// Preserve the legacy tables until a user has verified the migrated credentials.
const _providerSchema = '''
CREATE TABLE api_providers (
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, base TEXT NOT NULL,
  secret_ref TEXT NOT NULL UNIQUE, enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
  kind TEXT NOT NULL, checked_at INTEGER
);
CREATE TABLE provider_models (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  provider_id INTEGER NOT NULL REFERENCES api_providers(id) ON DELETE CASCADE,
  model TEXT NOT NULL, display_name TEXT NOT NULL,
  window INTEGER NOT NULL CHECK(window BETWEEN 1024 AND 2000000),
  enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
  source TEXT NOT NULL, capabilities TEXT NOT NULL DEFAULT '{}', fetched_at INTEGER,
  UNIQUE(provider_id, model)
);
CREATE TABLE partner_model_bindings (
  partner_id INTEGER PRIMARY KEY REFERENCES partners(id) ON DELETE CASCADE,
  model_id INTEGER NOT NULL REFERENCES provider_models(id) ON DELETE CASCADE,
  updated_at INTEGER NOT NULL
);
CREATE INDEX bindings_by_model ON partner_model_bindings(model_id);
CREATE VIEW partner_profiles AS
  SELECT p.id,p.name,p.persona,p.avatar,p.updated,p.memory_isolated,b.model_id
  FROM partners p LEFT JOIN partner_model_bindings b ON b.partner_id=p.id;
INSERT INTO api_providers(id,name,base,secret_ref,enabled,kind)
  SELECT id,name,base,secret_ref,1,'legacy' FROM models;
INSERT INTO provider_models(id,provider_id,model,display_name,window,enabled,source)
  SELECT id,id,model,model,window,1,'legacy' FROM models;
INSERT INTO partner_model_bindings(partner_id,model_id,updated_at)
  SELECT id,model_id,updated FROM partners WHERE model_id IS NOT NULL;
''';

class CatalogModel {
  CatalogModel(
    this.id, {
    String? name,
    this.window = 8192,
    this.enabled = false,
    this.source = 'manual',
    this.capabilities = const {},
    this.fetchedAt,
  }) : name = name ?? id;

  final String id, name, source;
  final int window;
  final int? fetchedAt;
  bool enabled;
  Map<String, bool> capabilities;
  factory CatalogModel.fromRow(Record row) => CatalogModel(
    row['model'] as String,
    name: row['display_name'] as String,
    window: row['window'] as int,
    enabled: row['enabled'] == 1,
    source: row['source'] as String,
    capabilities: Map<String, bool>.from(
      jsonDecode(row['capabilities'] as String) as Map,
    ),
    fetchedAt: row['fetched_at'] as int?,
  );
}

const _sharedSchema = '''
CREATE TABLE shared_memory_settings (
  id INTEGER PRIMARY KEY CHECK(id=1),
  inject_enabled INTEGER NOT NULL CHECK(inject_enabled IN (0,1))
);
INSERT INTO shared_memory_settings VALUES(1,1);
CREATE TABLE shared_memories (
  id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL,
  label TEXT NOT NULL, body TEXT NOT NULL, pinned INTEGER NOT NULL CHECK(pinned IN (0,1)),
  source_partner_id INTEGER REFERENCES partners(id) ON DELETE SET NULL,
  source_message_id INTEGER REFERENCES messages(id) ON DELETE SET NULL,
  origin TEXT NOT NULL CHECK(origin IN ('manual','promotion','chat')),
  created INTEGER NOT NULL, updated INTEGER NOT NULL
);
CREATE UNIQUE INDEX shared_labels ON shared_memories(label COLLATE NOCASE) WHERE label!='';
CREATE INDEX shared_recent ON shared_memories(pinned,updated,id);
-- Revoking a shared copy must not re-expose the original via partner-to-partner recall.
CREATE TABLE shared_memory_sources (
  memory_id INTEGER PRIMARY KEY REFERENCES memories(id) ON DELETE CASCADE,
  shared_id INTEGER UNIQUE REFERENCES shared_memories(id) ON DELETE SET NULL
);
''';

const sharedMemoryTypes = ['基本信息', '偏好', '习惯', '目标', '边界', '其他'];
