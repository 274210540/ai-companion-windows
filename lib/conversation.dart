part of 'store.dart';

void _upgradeConversation(Database db) {
  void column(String table, String name, String type) {
    if (!db.select('PRAGMA table_info($table)').any((c) => c['name'] == name)) {
      db.execute('ALTER TABLE $table ADD COLUMN $name $type');
    }
  }

  for (final table in ['drafts', 'outbox']) {
    column(
      table,
      'quote_message_id',
      'INTEGER REFERENCES messages(id) ON DELETE SET NULL',
    );
    column(table, 'quote_excerpt', 'TEXT');
    db.execute(
      """CREATE TRIGGER IF NOT EXISTS clear_${table}_quote AFTER UPDATE OF quote_message_id ON $table
    WHEN NEW.quote_message_id IS NULL AND NEW.quote_excerpt IS NOT NULL BEGIN
      UPDATE $table SET quote_excerpt=NULL WHERE rowid=NEW.rowid;
    END;""",
    );
  }
  column('messages', 'selected_version', 'INTEGER');
  column('messages', 'reply_model', 'INTEGER');
  column('memory_events', 'valid_until', 'INTEGER');
  column('memory_events', 'temporal', "TEXT NOT NULL DEFAULT 'durable'");
  db.execute("""
CREATE TABLE IF NOT EXISTS app_preferences(name TEXT PRIMARY KEY,value INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS message_quotes(
 message_id INTEGER PRIMARY KEY REFERENCES messages ON DELETE CASCADE,
 quoted_message_id INTEGER REFERENCES messages ON DELETE SET NULL,
 quoted_role TEXT NOT NULL, excerpt TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS quote_source ON message_quotes(quoted_message_id);
CREATE TRIGGER IF NOT EXISTS clear_quote BEFORE DELETE ON messages BEGIN
 UPDATE message_quotes SET excerpt='' WHERE quoted_message_id=OLD.id;
END;
CREATE TABLE IF NOT EXISTS message_revisions(
 message_id INTEGER NOT NULL REFERENCES messages ON DELETE CASCADE,version INTEGER NOT NULL,
 body TEXT NOT NULL,model_id INTEGER,created INTEGER NOT NULL,PRIMARY KEY(message_id,version));
CREATE TABLE IF NOT EXISTS memory_writes(
 operation INTEGER NOT NULL REFERENCES messages ON DELETE CASCADE,
 memory_id INTEGER NOT NULL REFERENCES memories ON DELETE CASCADE,
 action TEXT NOT NULL,evidence TEXT NOT NULL,PRIMARY KEY(operation,memory_id));
INSERT OR IGNORE INTO memory_writes
 SELECT e.message_id,m.id,'updated',m.body FROM memory_events e JOIN memories m ON m.id=e.memory_id
 WHERE e.message_id IS NOT NULL AND e.automatic=1 AND m.state='confirmed';
CREATE TABLE IF NOT EXISTS contact_muted_topics(
 partner_id INTEGER NOT NULL REFERENCES partners ON DELETE CASCADE,
 topic TEXT NOT NULL,created INTEGER NOT NULL,PRIMARY KEY(partner_id,topic));
""");
}

extension Conversation on Store {
  int onboardingStep(Record? profile) {
    if (profile == null) return 1;
    final modelId = profile['model_id'] as int?;
    if (modelId == null || model(modelId) == null) {
      return providers().any(
            (p) => p['enabled'] == 1 && (p['active'] as int) > 0,
          )
          ? 3
          : 2;
    }
    return preference('onboarding_confirmed') ||
            _db.select(
              "SELECT 1 FROM messages m JOIN sessions s ON s.id=m.session_id WHERE s.partner_id=? AND m.role='user' LIMIT 1",
              [profile['id']],
            ).isNotEmpty
        ? 4
        : 3;
  }

  String _preChatOnlyKey(int partner) => 'pre_chat_only_blocked_$partner';

  int _encodeBlockedCaps(Set<String> caps) {
    var mask = 0;
    for (var i = 0; i < Capability.values.length; i++) {
      if (caps.contains(Capability.values[i].name)) mask |= 1 << i;
    }
    return mask;
  }

  Set<String> _decodeBlockedCaps(int mask) {
    final out = <String>{};
    for (var i = 0; i < Capability.values.length; i++) {
      if ((mask & (1 << i)) != 0) out.add(Capability.values[i].name);
    }
    return out;
  }

  void chatOnly(int partner) {
    if (!tools.isChatOnly(partner)) {
      _db.execute(
        'INSERT OR REPLACE INTO app_preferences(name,value) VALUES(?,?)',
        [_preChatOnlyKey(partner), _encodeBlockedCaps(tools.blocked(partner))],
      );
    }
    tools.setPartner(
      partner,
      tools.mode(partner),
      Capability.values.map((c) => c.name).toSet(),
    );
  }

  Set<String> takePreChatOnlyBlocked(int partner) {
    final key = _preChatOnlyKey(partner);
    final row = _db.select('SELECT value FROM app_preferences WHERE name=?', [
      key,
    ]).firstOrNull;
    if (row == null) return <String>{};
    _db.execute('DELETE FROM app_preferences WHERE name=?', [key]);
    final decoded = _decodeBlockedCaps(row['value'] as int);
    if (Capability.values.every((c) => decoded.contains(c.name))) {
      return <String>{};
    }
    return decoded;
  }

  void clearPreChatOnlyBlocked(int partner) {
    _db.execute('DELETE FROM app_preferences WHERE name=?', [
      _preChatOnlyKey(partner),
    ]);
  }

  List<Record> turnMemories(int partner, int user) {
    final writes = _db.select(
      """SELECT w.* FROM memory_writes w JOIN messages u ON u.id=w.operation JOIN sessions s ON s.id=u.session_id
      WHERE s.partner_id=? AND w.operation=? AND u.role='user'""",
      [partner, user],
    );
    if (writes.isEmpty) return [];
    final byId = {for (final w in writes) w['memory_id'] as int: w};
    return [
      for (final m in availableMemories(partner, ids: byId.keys.toList()))
        if (m['partner_id'] == partner) {...m, ...byId[m['id']]!},
    ];
  }

  void undoMemories(int partner, int user, Set<int> ids) => _transaction(() {
    final rows = turnMemories(partner, user);
    for (final id in ids) {
      if (!rows.any((m) => m['id'] == id && m['action'] == 'inserted')) {
        throw StateError('记忆归属已变化，请重新核对');
      }
      deleteMemory(partner, id);
    }
  });

  bool preference(String key) =>
      _db.select('SELECT value FROM app_preferences WHERE name=?', [
        key,
      ]).firstOrNull?['value'] ==
      1;
  void setPreference(String key, bool on) => _db.execute(
    'INSERT OR REPLACE INTO app_preferences VALUES(?,?)',
    [key, on ? 1 : 0],
  );

  void quote(int session, int? id, [String? excerpt]) {
    final row = _db.select(
      "SELECT body FROM ${Store._chatMessages} WHERE id=? AND session_id=? AND state='complete'",
      [id, session],
    ).firstOrNull;
    final body = row?['body'] as String?;
    final value = excerpt ?? body;
    if (id != null &&
        (body == null ||
            value == null ||
            value.trim().isEmpty ||
            !body.contains(value))) {
      throw StateError('引用消息已失效');
    }
    _db.execute(
      """INSERT INTO drafts(session_id,quote_message_id,quote_excerpt) VALUES(?,?,?)
    ON CONFLICT(session_id) DO UPDATE SET quote_message_id=excluded.quote_message_id,quote_excerpt=excluded.quote_excerpt""",
      [session, id, id == null ? null : value],
    );
  }

  Record? draftQuote(int session) => _db
      .select(
        """SELECT m.id,m.role,d.quote_excerpt AS excerpt
   FROM drafts d JOIN messages m ON m.id=d.quote_message_id AND m.session_id=d.session_id
   WHERE d.session_id=? AND m.state='complete'""",
        [session],
      )
      .firstOrNull;

  void _attachQuote(int session, int user, Record? queued) {
    final q = queued ?? draftQuote(session);
    if (q == null) return;
    final source = q[queued == null ? 'id' : 'quote_message_id'];
    final excerpt = q[queued == null ? 'excerpt' : 'quote_excerpt'];
    if (source == null || excerpt == null) return;
    _db.execute(
      """INSERT INTO message_quotes SELECT ?,id,role,? FROM messages
       WHERE id=? AND session_id=? AND state='complete' AND id<?""",
      [user, excerpt, source, session, user],
    );
    if (queued == null) quote(session, null);
  }

  String? quotedContext(int session, int user) {
    final row = _db
        .select(
          """SELECT q.quoted_role,q.excerpt FROM message_quotes q
      JOIN messages m ON m.id=q.quoted_message_id JOIN messages u ON u.id=q.message_id
      WHERE u.id=? AND m.session_id=? AND u.session_id=m.session_id AND m.state='complete'""",
          [user, session],
        )
        .firstOrNull;
    return row == null
        ? null
        : jsonEncode({'来源': row['quoted_role'], '摘录': row['excerpt']});
  }

  int? _confirmChange(
    int partner,
    int session,
    int id,
    MessageImpactKind kind,
    MessageImpact expected,
    PlanResolution? decision,
  ) {
    const stale = StaleMessageImpactException('消息或关联内容有变化，请重新核对后确认。');
    if (expected.kind != kind || expected.baseline.targetMessageId != id) {
      throw stale;
    }
    final MessageImpact current;
    try {
      current = _impact(partner, session, id, kind);
    } on StateError {
      throw stale;
    }
    final a = expected.baseline, b = current.baseline;
    if (a.targetBodySignature != b.targetBodySignature ||
        a.pairedAssistantId != b.pairedAssistantId ||
        a.pairedAssistantSelectedVersion != b.pairedAssistantSelectedVersion ||
        a.pairedAssistantBodySignature != b.pairedAssistantBodySignature ||
        a.dependenciesSignature != b.dependenciesSignature) {
      throw stale;
    }
    if (current.linkedPlans.isNotEmpty && decision == null) {
      throw StateError('请明确选择关联计划去留。');
    }
    if (decision == PlanResolution.cancel) {
      for (final p in current.linkedPlans) {
        removeRule(p.ruleId);
      }
    }
    return b.pairedAssistantId;
  }

  Record? _editableReply(int partner, int session, int user) {
    final reply = _db
        .select(
          """
      SELECT a.id, a.body, a.selected_version FROM messages u
      JOIN messages a ON a.session_id=u.session_id AND a.turn_id=u.turn_id
      JOIN sessions s ON s.id=u.session_id
      WHERE s.partner_id=? AND u.session_id=? AND u.id=?
        AND u.role='user' AND u.state='complete' AND a.role='assistant' AND a.id>u.id
        AND NOT EXISTS(SELECT 1 FROM task_sources WHERE message_id=u.id)
        AND NOT EXISTS(SELECT 1 FROM contact_inbox WHERE message_id=u.id)
      """,
          [partner, session, user],
        )
        .firstOrNull;
    if (reply == null) return null;
    try {
      revisionTurn(partner, session, reply['id'] as int);
      return reply;
    } on StateError {
      return null;
    }
  }

  MessageImpact _impact(
    int partner,
    int session,
    int id,
    MessageImpactKind kind,
  ) {
    final target = _db
        .select(
          """
      SELECT m.body FROM messages m JOIN sessions s ON s.id=m.session_id
      WHERE s.partner_id=? AND s.id=? AND m.id=?
        AND NOT EXISTS(SELECT 1 FROM messages live
          WHERE live.session_id=m.session_id AND live.turn_id=m.turn_id AND live.state='streaming')
      """,
          [partner, session, id],
        )
        .firstOrNull;
    if (target == null) throw StateError('消息不可用或仍在生成。');
    final editing = kind == MessageImpactKind.editTurn;
    final reply = editing ? _editableReply(partner, session, id) : null;
    if (editing && reply == null) throw StateError('只能编辑最近一轮已完成的普通问答。');
    final replyId = reply?['id'] as int?;
    final ids = [id, replyId ?? id];
    final quotes = _db
        .select(
          """
      SELECT (SELECT count(*) FROM message_quotes q JOIN messages m ON m.id=q.message_id
              WHERE m.session_id=? AND q.quoted_message_id IN (?,?)) AS history,
             EXISTS(SELECT 1 FROM drafts WHERE session_id=? AND quote_message_id IN (?,?)) AS draft,
             (SELECT count(*) FROM outbox WHERE session_id=? AND quote_message_id IN (?,?)) AS queued
      """,
          [session, ...ids, session, ...ids, session, ...ids],
        )
        .single;

    // Include manually saved evidence as well as automatic inserts and updates.
    final memories = _db.select(
      """
      SELECT m.id,m.label,m.body,w.action,links.shared_id FROM memories m
      LEFT JOIN memory_writes w ON w.memory_id=m.id AND w.operation IN (?,?)
      LEFT JOIN memory_events e ON e.memory_id=m.id
      LEFT JOIN shared_memory_sources links ON links.memory_id=m.id
      WHERE m.partner_id=? AND (w.operation IS NOT NULL OR m.source_id IN (?,?) OR e.message_id IN (?,?))
      ORDER BY m.id,w.operation DESC
      """,
      [...ids, partner, ...ids, ...ids],
    );
    final local = <int, ImpactMemoryItem>{};
    final copies = <int>{};
    for (final row in memories) {
      final memoryId = row['id'] as int;
      local[memoryId] = ImpactMemoryItem(
        id: memoryId,
        label: row['label'] as String,
        body: row['body'] as String,
        action: row['action'] as String? ?? 'source',
      );
      if (row['shared_id'] case final int shared) copies.add(shared);
    }
    final shared = _db.select(
      """
      SELECT id,label,body FROM shared_memories WHERE source_partner_id=?
        AND (source_message_id IN (?,?) OR id IN (SELECT value FROM json_each(?))) ORDER BY id
      """,
      [partner, ...ids, jsonEncode(copies.toList())],
    );
    final plans = _db.select(
      """
      SELECT id,kind,body,due,state,period FROM contact_rules
      WHERE partner_id=? AND session_id=? AND source IN (?,?) AND state IN ('on','pending','paused')
      ORDER BY id
      """,
      [partner, session, ...ids],
    );

    String signature(Record row) =>
        sha256.convert(utf8.encode(row['body'] as String)).toString();
    return MessageImpact(
      kind: kind,
      baseline: MessageImpactBaseline(
        targetMessageId: id,
        dependenciesSignature: sha256
            .convert(
              utf8.encode(
                jsonEncode([quotes, ...memories, ...shared, ...plans]),
              ),
            )
            .toString(),
        targetBodySignature: signature(target),
        pairedAssistantId: replyId,
        pairedAssistantBodySignature: reply == null ? null : signature(reply),
        pairedAssistantSelectedVersion: reply?['selected_version'] as int?,
        linkedPlanIds: List.unmodifiable(plans.map((p) => p['id'] as int)),
      ),
      quotedByHistoryCount: quotes['history'] as int,
      referencedByDraft: quotes['draft'] == 1,
      referencedByOutboxCount: quotes['queued'] as int,
      turnMemories: List.unmodifiable(local.values),
      sharedCopies: List.unmodifiable(
        shared.map(
          (c) => ImpactSharedCopy(
            sharedId: c['id'] as int,
            label: c['label'] as String,
            body: c['body'] as String,
          ),
        ),
      ),
      linkedPlans: List.unmodifiable(
        plans.map(
          (p) => ImpactPlanItem(
            ruleId: p['id'] as int,
            kind: p['kind'] as String,
            body: p['body'] as String,
            dueLabel: DateTime.fromMillisecondsSinceEpoch(p['due'] as int)
                .toString()
                .substring(0, 16),
          ),
        ),
      ),
    );
  }

  Turn revisionTurn(int partner, int session, int id) {
    final m = _db
        .select(
          """SELECT u.id FROM messages a JOIN messages u ON u.session_id=a.session_id AND u.turn_id=a.turn_id AND u.role='user'
       JOIN sessions s ON s.id=a.session_id WHERE s.partner_id=? AND s.id=? AND a.id=?
       AND a.role='assistant' AND a.state='complete' AND a.selected_version IS NOT NULL
       AND NOT EXISTS(SELECT 1 FROM messages WHERE session_id=s.id AND id>a.id)
       AND NOT EXISTS(SELECT 1 FROM task_sources WHERE message_id=a.id)
       AND NOT EXISTS(SELECT 1 FROM contact_inbox WHERE message_id=a.id)
       AND NOT EXISTS(SELECT 1 FROM outbox WHERE session_id=s.id AND NOT EXISTS(SELECT 1 FROM drafts WHERE session_id=s.id AND paused=1))""",
          [partner, session, id],
        )
        .firstOrNull;
    if (m == null) throw StateError('当前消息不可重新生成');
    return (userId: m['id'] as int, assistantId: id, sessionId: session);
  }

  void revise(
    int partner,
    Turn turn, {
    String? body,
    int? model,
    int? version,
  }) => _transaction(() {
    final id = turn.assistantId;
    if (revisionTurn(partner, turn.sessionId, id) != turn) {
      throw StateError('会话已变化');
    }
    _db.execute(
      """INSERT OR IGNORE INTO message_revisions
       SELECT id,1,body,reply_model,created FROM messages WHERE id=?""",
      [id],
    );
    var selected = version;
    if (selected == null) {
      if (body == null || body.trim().isEmpty) throw StateError('缺少回复');
      selected =
          (_db.select(
                'SELECT count(*) n FROM message_revisions WHERE message_id=?',
                [id],
              ).single['n']
              as int) +
          1;
      if (selected > 5) throw StateError('已达 5 个版本上限');
      _db.execute('INSERT INTO message_revisions VALUES(?,?,?,?,?)', [
        id,
        selected,
        body,
        model,
        _now,
      ]);
    }
    final row = _db.select(
      'SELECT * FROM message_revisions WHERE message_id=? AND version=?',
      [id, selected],
    ).single;
    // A saved reply belongs to that text, not the next version at the same ID.
    if (_db.select('SELECT 1 FROM messages WHERE id=? AND body<>?', [
      id,
      row['body'],
    ]).isNotEmpty) {
      _db.execute('UPDATE memories SET source_id=NULL WHERE source_id=?', [id]);
      _db.execute(
        'UPDATE memory_events SET message_id=NULL WHERE message_id=?',
        [id],
      );
      _db.execute(
        'UPDATE shared_memories SET source_message_id=NULL WHERE source_message_id=?',
        [id],
      );
    }
    _db.execute(
      'UPDATE messages SET body=?,selected_version=?,reply_model=? WHERE id=?',
      [row['body'], selected, row['model_id'], id],
    );
    if (isRpSession(turn.sessionId)) {
      final tRow = _db
          .select('SELECT turn_id FROM messages WHERE id=?', [id])
          .firstOrNull;
      final turnId = (tRow?['turn_id'] as int?) ?? id;
      _reapplyRpTurnVariablesInTx(
        sessionId: turn.sessionId,
        turnId: turnId,
        rawReply: row['body'] as String,
      );
    }
  });
}
