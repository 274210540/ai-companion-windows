part of 'store.dart';

const _outboxSchema = '''
CREATE TABLE drafts(session_id INTEGER PRIMARY KEY REFERENCES sessions ON DELETE CASCADE,
  body TEXT NOT NULL DEFAULT '', paused INTEGER NOT NULL DEFAULT 0);
CREATE TABLE outbox(id INTEGER PRIMARY KEY AUTOINCREMENT,session_id INTEGER NOT NULL REFERENCES sessions ON DELETE CASCADE,
  position INTEGER NOT NULL,body TEXT NOT NULL,model_id INTEGER REFERENCES provider_models ON DELETE SET NULL);
CREATE INDEX waiting ON outbox(session_id,position);
CREATE TABLE queued_turns(message_id INTEGER PRIMARY KEY REFERENCES messages ON DELETE CASCADE);
''';

extension Outbox on Store {
  String draft(int session) =>
      _db.select('SELECT body FROM drafts WHERE session_id=?', [
            session,
          ]).firstOrNull?['body']
          as String? ??
      '';
  void saveDraft(int session, String value) => _db.execute(
    '''INSERT INTO drafts(session_id,body) SELECT id,? FROM sessions WHERE id=?
    ON CONFLICT(session_id) DO UPDATE SET body=excluded.body''',
    [value, session],
  );
  bool paused(int session) =>
      _db.select('SELECT paused FROM drafts WHERE session_id=?', [
        session,
      ]).firstOrNull?['paused'] ==
      1;
  void pause(int session, bool value) => _db.execute(
    '''INSERT INTO drafts(session_id,paused) SELECT id,? FROM sessions WHERE id=?
    ON CONFLICT(session_id) DO UPDATE SET paused=excluded.paused''',
    [value ? 1 : 0, session],
  );
  List<Record> waiting(int session) => _db.select(
    'SELECT * FROM outbox WHERE session_id=? ORDER BY position,id',
    [session],
  );
  void _checkQueued(String value) {
    if (value.trim().isEmpty ||
        value.length > 20000 ||
        value.trim().startsWith('所有伙伴都记住')) {
      throw ArgumentError('请输入普通聊天消息，最多 20000 字。共享指令请直接发送。');
    }
  }

  void enqueue(int session, String text) => _transaction(() {
    _checkQueued(text);
    final owner = _db.select(
      'SELECT p.model_id FROM sessions s JOIN partner_profiles p ON p.id=s.partner_id WHERE s.id=?',
      [session],
    ).single;
    _db.execute(
      '''INSERT INTO outbox(session_id,position,body,model_id)
      SELECT ?,coalesce(MAX(position),0)+1,?,? FROM outbox WHERE session_id=?''',
      [session, text.trim(), owner['model_id'], session],
    );
    final id = _db.lastInsertRowId;
    if (draftQuote(session) case final q?) {
      _db.execute(
        'UPDATE outbox SET quote_message_id=?,quote_excerpt=? WHERE id=?',
        [q['id'], q['excerpt'], id],
      );
      quote(session, null);
    }
    saveDraft(session, '');
  });
  void resume(int session, int modelId) => _transaction(() {
    if (_db.select(
          'SELECT s.id FROM sessions s JOIN partner_profiles p ON p.id=s.partner_id WHERE s.id=? AND p.model_id=?',
          [session, modelId],
        ).isEmpty ||
        model(modelId) == null) {
      throw StateError('模型不可用');
    }
    _db.execute('UPDATE outbox SET model_id=? WHERE session_id=?', [
      modelId,
      session,
    ]);
    pause(session, false);
  });
  void editWaiting(int session, int id, String text) {
    _checkQueued(text);
    _db.execute('UPDATE outbox SET body=? WHERE session_id=? AND id=?', [
      text.trim(),
      session,
      id,
    ]);
    if (_db.updatedRows != 1) throw StateError('该条消息已移出队列。');
  }

  void removeWaiting(int session, {int? id}) {
    _db.execute(
      'DELETE FROM outbox WHERE session_id=? AND (? IS NULL OR id=?)',
      [session, id, id],
    );
    if (waiting(session).isEmpty) pause(session, false);
  }

  void moveWaiting(int session, int id, int delta) => _transaction(() {
    final rows = waiting(session);
    final i = rows.indexWhere((r) => r['id'] == id);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= rows.length || delta.abs() != 1) return;
    for (final (x, y) in [(i, j), (j, i)]) {
      _db.execute('UPDATE outbox SET position=? WHERE id=? AND session_id=?', [
        rows[y]['position'],
        rows[x]['id'],
        session,
      ]);
    }
  });
  Record _dequeue(int session, int id, String text) {
    final head = waiting(session).firstOrNull;
    if (paused(session) ||
        head == null ||
        head['id'] != id ||
        head['body'] != text ||
        _db.select(
          'SELECT s.id FROM sessions s JOIN partner_profiles p ON s.partner_id=p.id WHERE s.id=? AND p.model_id=?',
          [session, head['model_id']],
        ).isEmpty) {
      throw StateError('队列或模型已变化。');
    }
    _db.execute('DELETE FROM outbox WHERE session_id=? AND id=?', [
      session,
      id,
    ]);
    return head;
  }
}
