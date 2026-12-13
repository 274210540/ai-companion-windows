import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'memory_candidate.dart';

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

class Store {
  Store._(this.directory, this._db);
  final Directory directory;
  final Database _db;
  static const _schemaVersion = 2;

  static Store open(Directory directory) {
    directory.createSync(recursive: true);
    final db = sqlite3.open(p.join(directory.path, 'companion.sqlite3'));
    final store = Store._(directory, db);
    try {
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 3000');
      db.execute('PRAGMA secure_delete = ON');
      final version =
          db.select('PRAGMA user_version').single.values.single as int;
      if (version > _schemaVersion) throw StateError('数据库需要更高版本的应用。');
      if (version < _schemaVersion) {
        store._transaction(() {
          if (version == 0) db.execute(_initialSchema);
          if (version < 2) {
            db.execute('''
              ALTER TABLE partners ADD COLUMN memory_isolated INTEGER NOT NULL
                DEFAULT 1 CHECK(memory_isolated IN (0, 1))
            ''');
          }
          db.execute('PRAGMA user_version = $_schemaVersion');
        });
      }
      db.execute(
        "UPDATE messages SET state = 'interrupted', error = '应用关闭，请重试。' WHERE state = 'streaming'",
      );
      return store;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  void close() => _db.close();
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
    SELECT p.*, recent.body AS recent_text, recent.session_id AS recent_session FROM partners p
    LEFT JOIN messages recent ON recent.id = (
      SELECT m.id FROM messages m JOIN sessions s ON s.id = m.session_id
      WHERE s.partner_id = p.id AND m.role = 'user' ORDER BY m.id DESC LIMIT 1
    )
    ORDER BY COALESCE(recent.created, p.updated) DESC, p.id DESC
  ''');
  Record? partner(int id) =>
      _db.select('SELECT * FROM partners WHERE id = ?', [id]).firstOrNull;
  List<Record> models() => _db.select('SELECT * FROM models ORDER BY name, id');
  Record? model(int id) =>
      _db.select('SELECT * FROM models WHERE id = ?', [id]).firstOrNull;

  int saveModel(
    int? id,
    String name,
    String base,
    String modelName,
    int window,
    String secret,
  ) {
    if (name.trim().isEmpty ||
        modelName.trim().isEmpty ||
        window < 1024 ||
        window > 2000000) {
      throw ArgumentError('模型参数有误。');
    }
    final values = [name.trim(), base, modelName.trim(), window, secret];
    if (id == null) {
      _db.execute(
        'INSERT INTO models(name, base, model, window, secret_ref) VALUES (?, ?, ?, ?, ?)',
        values,
      );
      return _db.lastInsertRowId;
    }
    _db.execute(
      'UPDATE models SET name = ?, base = ?, model = ?, window = ?, secret_ref = ? WHERE id = ?',
      [...values, id],
    );
    return id;
  }

  void assignModel(int id, int? modelId) {
    _db.execute('UPDATE partners SET model_id = ?, updated = ? WHERE id = ?', [
      modelId,
      _now,
      id,
    ]);
  }

  File avatarFile(String path) =>
      File(p.join(directory.path, 'avatars', p.basename(path)));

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

  void deletePartner(int id) {
    final avatar = _transaction(() {
      final path = partner(id)?['avatar'] as String?;
      _db.execute('DELETE FROM partners WHERE id = ?', [id]);
      return path;
    });
    _deleteAvatar(avatar);
  }

  List<Record> sessions(int partnerId) => _db.select(
    '''
    SELECT s.*, (SELECT substr(body, 1, 100) FROM messages WHERE session_id = s.id AND role = 'user' ORDER BY id LIMIT 1) AS title,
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

  void deleteSession(int partnerId, int sessionId) {
    _db.execute('DELETE FROM sessions WHERE partner_id = ? AND id = ?', [
      partnerId,
      sessionId,
    ]);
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
      SELECT m.*, original.body AS turn_input FROM messages m
      JOIN sessions s ON s.id = m.session_id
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
        FROM messages m JOIN sessions s ON s.id = m.session_id
        WHERE s.partner_id = ?
          ${sessionId == null ? '' : 'AND s.id = ?'}
          ${role == null ? '' : 'AND m.role = ?'}
          ${before == null ? '' : 'AND m.id < ?'}
          AND match_at > 0
        ORDER BY m.id DESC LIMIT ?
      )
      SELECT id, session_id, role, created,
        (SELECT substr(body, 1, 80) FROM messages
          WHERE session_id = hits.session_id AND role = 'user' ORDER BY id LIMIT 1) AS title,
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

  Turn beginTurn(int partnerId, int sessionId, String text) => _transaction(() {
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
    _db.execute(
      "INSERT INTO messages(session_id, turn_id, role, body, state, created) VALUES (?, ?, 'assistant', '', 'streaming', ?)",
      [sessionId, next, now],
    );
    final result = (
      sessionId: sessionId,
      userId: userId,
      assistantId: _db.lastInsertRowId,
    );
    final requested = RegExp(r'^记住\s*[:：]\s*([\s\S]+)$')
        .firstMatch(body)
        ?.group(1)
        ?.trim();
    if (requested != null && requested.isNotEmpty && requested.length <= 4000) {
      _candidate(partnerId, userId, requested);
    } else if (suggestMemory(body) case final fact?) {
      final duplicate = _db.select(
        'SELECT id FROM memories WHERE partner_id = ? AND body = ? COLLATE NOCASE LIMIT 1',
        [partnerId, fact.body],
      );
      if (duplicate.isEmpty) {
        _candidate(
          partnerId,
          userId,
          fact.body,
          type: fact.type,
          label: fact.label,
        );
      }
    }
    return result;
  });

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
  }) {
    _db.execute(
      '''
      UPDATE messages SET body = ?, state = ?, error = ? WHERE id = ? AND session_id = ?
      AND role = 'assistant' AND state = 'streaming' AND
      session_id IN (SELECT id FROM sessions WHERE partner_id = ? AND id = ?)
    ''',
      [
        body,
        state,
        error,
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
      JOIN messages a ON a.session_id = u.session_id AND a.turn_id = u.turn_id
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
      SELECT m.*, CASE WHEN m.partner_id != viewer.id THEN owner.name END AS shared_from
      FROM memories m
      JOIN partners owner ON owner.id = m.partner_id
      JOIN partners viewer ON viewer.id = ?
      WHERE (
        (m.partner_id = viewer.id AND (? = 1 OR m.state = 'confirmed'))
        OR (viewer.memory_isolated = 0 AND owner.memory_isolated = 0 AND m.state = 'confirmed')
      ) AND (instr(lower(m.body), lower(?)) > 0 OR instr(lower(m.label), lower(?)) > 0)
      ${ids == null ? '' : 'AND m.id IN (${ids.map((_) => '?').join(', ')})'}
      ORDER BY (m.partner_id != viewer.id), m.pinned DESC, m.updated DESC, m.id DESC
    ''',
    [partnerId, includePending ? 1 : 0, search.trim(), search.trim(), ...?ids],
  );

  Record candidate(int partnerId, int sessionId, int messageId) =>
      _transaction(() {
        final text = userText(partnerId, sessionId, messageId);
        final id = _candidate(
          partnerId,
          messageId,
          text.substring(0, min(4000, text.length)),
        );
        return _db.select(
          'SELECT * FROM memories WHERE partner_id = ? AND id = ?',
          [partnerId, id],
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
    WHERE s.partner_id = ? AND m.id = ? AND m.role = 'user'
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
    int? replaceId,
  }) => _transaction(() {
    final text = body.trim();
    final tag = label.trim();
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
    if (confirmed && tag.isNotEmpty) {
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
      return _db.lastInsertRowId;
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

  void deleteMemory(int partnerId, int id) => _db.execute(
    'DELETE FROM memories WHERE partner_id = ? AND id = ?',
    [partnerId, id],
  );

  void clearMemories(int partnerId) =>
      _db.execute('DELETE FROM memories WHERE partner_id = ?', [partnerId]);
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
