part of 'store.dart';

const _proactiveSchema = """
CREATE TABLE IF NOT EXISTS contact_options(name TEXT PRIMARY KEY, value INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS contact_pauses(partner_id INTEGER PRIMARY KEY REFERENCES partners ON DELETE CASCADE);
CREATE TABLE IF NOT EXISTS contact_rules(
 id INTEGER PRIMARY KEY AUTOINCREMENT,partner_id INTEGER NOT NULL REFERENCES partners ON DELETE CASCADE,
 session_id INTEGER NOT NULL REFERENCES sessions ON DELETE CASCADE,
 kind TEXT NOT NULL,body TEXT NOT NULL,due INTEGER NOT NULL,period INTEGER NOT NULL DEFAULT 0,
 state TEXT NOT NULL,origin TEXT NOT NULL,source INTEGER UNIQUE REFERENCES messages ON DELETE SET NULL,created INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS due_rules ON contact_rules(state,due);
CREATE TABLE IF NOT EXISTS contact_inbox(
 message_id INTEGER PRIMARY KEY REFERENCES messages ON DELETE CASCADE,
 rule_id INTEGER REFERENCES contact_rules ON DELETE SET NULL,kind TEXT NOT NULL,reason TEXT NOT NULL,
 occurrence INTEGER NOT NULL,delivered INTEGER NOT NULL,seen INTEGER NOT NULL DEFAULT 0,UNIQUE(rule_id,occurrence));
CREATE INDEX IF NOT EXISTS contact_sent ON contact_inbox(delivered);
""";
const contactLabels = {
  'remind': '定时提醒',
  'follow': '后续关心',
  'hello': '定时问候',
  'review': '周期回顾',
  'task': '电脑任务通知',
};
const contactDefaults = <String, int>{
  'enabled': 0,
  'pause': 0,
  'until': 0,
  'remind': 1,
  'follow': 0,
  'hello': 0,
  'review': 0,
  'task': 0,
  'quiet': 1,
  'start': 1350,
  'end': 480,
  'limit': 1,
  'gap': 6,
  'notify': 0,
  'preview': 0,
  'tray': 0,
  'compose': 0,
};
String clockLabel(int value) =>
    '${(value ~/ 60).toString().padLeft(2, "0")}:${(value % 60).toString().padLeft(2, "0")}';
String localLabel(int stamp) {
  final d = DateTime.fromMillisecondsSinceEpoch(stamp);
  return '${_day(d)} ${clockLabel(d.hour * 60 + d.minute)}';
}

typedef Suggestion = ({String kind, String body, DateTime? time, bool direct});

int? _number(String? text) {
  if (text == null || text.isEmpty) return null;
  final digit = int.tryParse(text);
  if (digit != null) return digit;
  const words = '零一二三四五六七八九';
  if (text == '两') return 2;
  if (text.length == 1 && words.contains(text)) return words.indexOf(text);
  final pair = text.split('十');
  if (pair.length != 2) return null;
  final a = pair.first.isEmpty ? 1 : words.indexOf(pair.first);
  final b = pair.last.isEmpty ? 0 : words.indexOf(pair.last);
  return a > 0 && b >= 0 ? a * 10 + b : null;
}

Suggestion? reminderFrom(String text, DateTime now) {
  text = text.replaceFirst('明午', '明天下午');
  if (text.length > 320 ||
      credentialText.hasMatch(text) ||
      RegExp(r'不要|别提醒|不用|取消|不必|假如|假设|如果|扮演|小说|例如|比如|[?？]|提醒我吗|能不能')
          .hasMatch(text)) {
    return null;
  }
  final direct =
      text.contains('提醒我') ||
      RegExp(r'(?:点|上午|下午|早上|明天|后天|分钟后|小时后|[:：]\d{2}).{0,6}(?:叫我|喊我)')
          .hasMatch(text);
  final explicitFollow =
      RegExp(
        r'(?:到时候|届时|点|时|分钟后|小时后|[:：]\d{2}).{0,14}(?:再)?问问?我(?:吧|呀|一下|考得怎么样)?[。！! ]*$',
      ).hasMatch(text) &&
      !RegExp('不要|不想|别|没让|不必|不要记|例如|角色|能否|是否|不需要').hasMatch(text);
  final follow =
      explicitFollow ||
      RegExp(
        r'问问我|(?:明天|周.|星期.|后天|结束后).{0,15}问我|跟进|回访|检查进度|我打算|我的目标|我计划|我们约好|面试结束',
      ).hasMatch(text);
  if (!direct && !follow) return null;
  DateTime? time;
  const numbers = r'[\d一二三四五六七八九十两零]+';
  final relative = RegExp('($numbers)(分钟|小时|天)(?:以|之)?后').firstMatch(text);
  if (relative != null) {
    final n = _number(relative[1]);
    if (n != null && n > 0 && n <= 10080) {
      time = now.add(
        Duration(
          minutes:
              n *
              (relative[2] == '分钟'
                  ? 1
                  : relative[2] == '小时'
                  ? 60
                  : 1440),
        ),
      );
    }
  } else {
    final clock = RegExp(
      '(上午|早上|中午|下午|傍晚|晚上|今晚|凌晨)?\\s*($numbers)(?:[:：](\\d{2})|[点时](半|$numbers)?分?)',
    ).firstMatch(text);
    if (clock != null) {
      var hour = _number(clock[2]);
      final minute = clock[4] == '半' ? 30 : _number(clock[3] ?? clock[4]) ?? 0;
      final period = clock[1] ?? '';
      if (hour != null && hour < 24 && minute < 60) {
        if (hour < 12 && RegExp(r'下午|中午|晚上|今晚|傍晚').hasMatch(period)) hour += 12;
        if (hour == 12 && period == '凌晨') hour = 0;
        var day = eventDate(text, now);
        final weekday = RegExp(r'(?:周|星期)([一二三四五六日天])').firstMatch(text);
        if (day == null && weekday != null) {
          final target = min(7, 1 + '一二三四五六日天'.indexOf(weekday[1]!));
          day = _day(
            DateTime(now.year, now.month, now.day + (target - now.weekday) % 7),
          );
        }
        final specific = day != null && day.length == 10
            ? DateTime.tryParse(day)
            : null;
        final unparsed = RegExp(
          r'下周|周[一二三四五六日天]|星期|下月|下个|年|月|号|每天|每周|以后|后天|下次|明早|明晚',
        ).hasMatch(text);
        if (specific != null || day == null && !unparsed) {
          final d = specific ?? now;
          time = DateTime(d.year, d.month, d.day, hour, minute);
        }
      }
    }
  }
  if (time != null && !time.isAfter(now)) time = null;
  final suffix = text.split(RegExp('提醒我|叫我|喊我')).last.trim();
  return (
    kind: direct ? 'remind' : 'follow',
    body: suffix.isEmpty ? text : suffix,
    time: time,
    direct:
        (direct || explicitFollow) &&
        time != null &&
        !RegExp('每周|每天|每月|大概|左右|或是|或者|可能|也许|提前|不要记').hasMatch(text),
  );
}

extension Contacts on Store {
  Map<String, int> get contactOptions => {
    ...contactDefaults,
    for (final row in _db.select('SELECT * FROM contact_options'))
      row['name'] as String: row['value'] as int,
  };
  void option(String name, int value) {
    if (!contactDefaults.containsKey(name) ||
        value < 0 ||
        switch (name) {
          'limit' => value < 1 || value > 10,
          'gap' => value > 24,
          'start' || 'end' => value >= 1440,
          'until' => false,
          _ => value > 1,
        }) {
      throw ArgumentError();
    }
    _db.execute('INSERT OR REPLACE INTO contact_options VALUES(?,?)', [
      name,
      value,
    ]);
  }

  bool silenced(int id) => _db.select(
    'SELECT 1 FROM contact_pauses WHERE partner_id=?',
    [id],
  ).isNotEmpty;
  void silence(int id, bool on) => _db.execute(
    on
        ? 'INSERT OR IGNORE INTO contact_pauses VALUES(?)'
        : 'DELETE FROM contact_pauses WHERE partner_id=?',
    [id],
  );
  List<Record> get rules => _db.select(
    """SELECT r.*,p.name FROM contact_rules r JOIN partners p ON r.partner_id=p.id
 WHERE r.state NOT IN ('sent','skipped') ORDER BY r.state='pending' DESC,r.due,r.id""",
  );
  List<Record> get inbox => _db.select(
    """SELECT i.*,m.session_id,m.body,s.partner_id,p.name FROM contact_inbox i JOIN messages m ON m.id=i.message_id
 JOIN sessions s ON s.id=m.session_id JOIN partners p ON p.id=s.partner_id ORDER BY delivered DESC,i.message_id DESC LIMIT 100""",
  );
  String? precedingContact(int partner, int session, int userMessage) {
    if (!_ownsSession(partner, session)) return null;
    return _db
            .select(
              """SELECT m.body FROM messages m JOIN contact_inbox i ON i.message_id=m.id
    WHERE m.id=(SELECT max(id) FROM messages WHERE session_id=? AND id<?)""",
              [session, userMessage],
            )
            .firstOrNull?['body']
        as String?;
  }

  int get unread =>
      _db
              .select('SELECT count(*) n FROM contact_inbox WHERE seen=0')
              .single['n']
          as int;
  void seen(int session) => _db.execute(
    'UPDATE contact_inbox SET seen=1 WHERE message_id IN (SELECT id FROM messages WHERE session_id=?)',
    [session],
  );
  void stateOfRule(int id, bool active) => _db.execute(
    "UPDATE contact_rules SET state=? WHERE id=? AND state IN ('on','paused')",
    [active ? 'on' : 'paused', id],
  );
  void removeRule(int id) =>
      _db.execute('DELETE FROM contact_rules WHERE id=?', [id]);
  int schedule(
    int partner,
    int session,
    String kind,
    String body,
    DateTime due, {
    int? source,
    int? replace,
    bool pending = false,
    int period = 0,
    String origin = '手动设置',
  }) {
    if (!contactLabels.containsKey(kind) ||
        !_ownsSession(partner, session) ||
        body.trim().isEmpty ||
        body.length > 400 ||
        credentialText.hasMatch(body) ||
        ![0, 1, 7].contains(period)) {
      throw ArgumentError('请核对伙伴、时间和提醒内容，勿包含凭据。');
    }
    final stamp = due.millisecondsSinceEpoch;
    final duplicate = _db.select(
      """SELECT id FROM contact_rules WHERE partner_id=? AND kind=? AND body=? AND (due/60000)=(?/60000) AND state NOT IN ('sent','skipped') AND id!=?""",
      [partner, kind, body.trim(), stamp, replace ?? -1],
    );
    if (duplicate.isNotEmpty) {
      if (replace != null) throw ArgumentError('同时间已有相同提醒。');
      return duplicate.first['id'] as int;
    }
    if (replace != null) {
      _db.execute(
        "UPDATE contact_rules SET kind=?,body=?,due=?,period=?,state='on',origin=? WHERE id=? AND partner_id=? AND session_id=?",
        [kind, body.trim(), stamp, period, origin, replace, partner, session],
      );
      if (_db.updatedRows != 1) throw StateError('提醒已变更。');
      return replace;
    }
    _db.execute(
      'INSERT INTO contact_rules(partner_id,session_id,kind,body,due,period,state,origin,source,created) VALUES(?,?,?,?,?,?,?,?,?,?)',
      [
        partner,
        session,
        kind,
        body.trim(),
        stamp,
        period,
        pending ? 'pending' : 'on',
        origin,
        source,
        _now,
      ],
    );
    return _db.lastInsertRowId;
  }

  String createFromChat(
    int partner,
    int session,
    String input,
    DateTime at,
  ) => _transaction(() {
    if (!_ownsSession(partner, session)) throw StateError('会话无效');
    if (isRpSession(session)) throw StateError('剧本会话已隔离现实记忆与提醒。');
    final n = _db.select(
      'SELECT coalesce(max(turn_id),0)+1 n FROM messages WHERE session_id=?',
      [session],
    ).single['n'];
    _db.execute(
      "INSERT INTO messages(session_id,turn_id,role,body,state,created) VALUES(?,?,'user',?,'complete',?)",
      [session, n, input, _now],
    );
    final user = _db.lastInsertRowId;
    _attachQuote(session, user, null);
    final receipt = suggestContact(
      partner,
      (sessionId: session, userId: user, assistantId: 0),
      input,
      at,
    );
    if (receipt == null) throw StateError('提醒未开启');
    _db.execute(
      "INSERT INTO messages(session_id,turn_id,role,body,state,created) VALUES(?,?,'assistant',?,'complete',?)",
      [session, n, receipt, _now],
    );
    return receipt;
  });
  String? suggestContact(int partner, Turn turn, String text, DateTime at) {
    final options = contactOptions;
    if (options['enabled'] != 1 || silenced(partner)) return null;
    final item = reminderFrom(text, at);
    if (item == null ||
        options[item.kind] != 1 ||
        _db.select('SELECT id FROM contact_rules WHERE source=?', [
          turn.userId,
        ]).isNotEmpty) {
      return null;
    }
    var subject = item.body;
    if (item.kind == 'follow') {
      final topic =
          _topic(subject) ?? _previousTopic(turn.sessionId, turn.userId);
      if (topic != null) {
        if (_muted(partner, topic)) return null;
        if (_topic(subject) == null) subject = '$topic · $subject';
      }
    }
    final due = item.time ?? DateTime(at.year, at.month, at.day + 1, 9);
    schedule(
      partner,
      turn.sessionId,
      item.kind,
      subject,
      due,
      source: turn.userId,
      pending: !item.direct,
      origin: item.direct ? '聊天中明确要求' : '对话建议',
    );
    return item.direct
        ? '${item.kind == 'follow' ? '已约好后续关心' : '已设置提醒'} · ${localLabel(due.millisecondsSinceEpoch)}'
        : '时间或意图待确认，请在主动消息中核对。';
  }

  bool quiet(DateTime at, Map<String, int> cfg) {
    if (cfg['quiet'] != 1) return false;
    final minute = at.hour * 60 + at.minute;
    final start = cfg['start']!, end = cfg['end']!;
    return start < end
        ? minute >= start && minute < end
        : minute >= start || minute < end;
  }

  String? _topic(String text) {
    if (RegExp('考试|高数|考完|考得|考的|没考好|考过|考研|期末考|考数学|考英语|出成绩').hasMatch(text)) {
      return '考试';
    }
    return RegExp('面试|答辩|比赛|旅行|演出|游泳|健身|毕业|搬家|工作|作业|项目').firstMatch(text)?[0];
  }

  String? _previousTopic(int session, int user) {
    final recent = _db.select(
      """SELECT m.body FROM messages m WHERE m.session_id=? AND m.id<?
    AND (m.role='user' OR m.turn_id<0) ORDER BY id DESC LIMIT 4""",
      [session, user],
    );
    for (final row in recent) {
      if (_topic(row['body'] as String) case final topic?) return topic;
    }
    return null;
  }

  bool _muted(int partner, String topic) => _db.select(
    'SELECT 1 FROM contact_muted_topics WHERE partner_id=? AND topic=?',
    [partner, topic],
  ).isNotEmpty;
  List<Record> get mutedTopics => _db.select(
    'SELECT t.*,p.name FROM contact_muted_topics t JOIN partners p ON p.id=t.partner_id ORDER BY created DESC',
  );
  void unmuteTopic(int partner, String topic) => _db.execute(
    'DELETE FROM contact_muted_topics WHERE partner_id=? AND topic=?',
    [partner, topic],
  );

  bool _realUpdate(String text) =>
      text.length <= 400 &&
      !_imagined.hasMatch(text) &&
      !RegExp('如果|比如|[?？]|还没|没考完|没结束|朋友|室友|同学|明天|后天|下周').hasMatch(text);

  bool _ended(String text) =>
      RegExp('考完了|没考好|考过了|结束了|通过了|没通过|答辩完了|面试完了|完成了|考得不错|考得很好|出成绩了')
          .hasMatch(text);

  bool _sameResult(String text, String body, bool ambiguous) {
    final subject = RegExp('高数|数学|英语|物理|化学|语文|线代');
    final a = subject.firstMatch(text)?[0], b = subject.firstMatch(body)?[0];
    if (a == null && ambiguous) return false;
    return a == null || b == null || a == b;
  }

  // Also cover plans created before this version started observing new turns.
  bool _alreadyAnswered(Record rule) {
    final body = rule['body'] as String;
    final topic = _topic(body);
    if (topic == null || rule['period'] != 0) return false;
    final session = rule['session_id'];
    final replies = _db.select(
      """SELECT body FROM messages WHERE session_id=? AND role='user'
      AND created>=? AND id>coalesce(?,0) AND length(body)<=400""",
      [session, rule['created'], rule['source']],
    );
    if (replies.isEmpty) return false;
    final ambiguous = _db
        .select(
          "SELECT body FROM contact_rules WHERE session_id=? AND kind='follow' AND state='on' AND id!=?",
          [session, rule['id']],
        )
        .any((r) => _topic(r['body'] as String) == topic);
    return replies.any((r) {
      final text = r['body'] as String;
      return _realUpdate(text) &&
          _ended(text) &&
          _topic(text) == topic &&
          _sameResult(text, body, ambiguous);
    });
  }

  void _observeFollow(int partner, int session, String text, int user) {
    if (!_realUpdate(text)) return;
    final mute = RegExp('以后.{0,4}别问|不用再关心|不要再问|以后不要提|别再问').hasMatch(text);
    final stop = RegExp('今天不想聊|先别问|不想说了').hasMatch(text);
    final ended = _ended(text);
    if (!mute && !stop && !ended) return;
    final rows = _db.select(
      """SELECT id,body FROM contact_rules WHERE partner_id=? AND session_id=? AND kind='follow' AND state IN ('on','pending','paused') ORDER BY id DESC""",
      [partner, session],
    );
    final topic =
        _topic(text) ?? (mute || stop ? _previousTopic(session, user) : null);
    if (topic == null && (!(mute || stop) || rows.isEmpty)) return;
    final key = topic ?? rows.first['body'] as String;
    if (mute) {
      _db.execute('INSERT OR IGNORE INTO contact_muted_topics VALUES(?,?,?)', [
        partner,
        key,
        _now,
      ]);
    }
    for (final row in rows) {
      final body = row['body'] as String;
      if ((_topic(body) ?? body) != key) continue;
      if (!mute &&
          ended &&
          !_sameResult(
            text,
            body,
            rows.where((r) => _topic(r['body'] as String) == key).length > 1,
          )) {
        continue;
      }
      _db.execute("UPDATE contact_rules SET state='skipped' WHERE id=?", [
        row['id'],
      ]);
    }
  }

  Record? dueContact(DateTime at) {
    final cfg = contactOptions;
    final now = at.millisecondsSinceEpoch;
    if (cfg['enabled'] != 1 ||
        cfg['pause'] == 1 ||
        cfg['until']! > now ||
        quiet(at, cfg)) {
      return null;
    }
    final day = DateTime(at.year, at.month, at.day).millisecondsSinceEpoch;
    final stats = _db
        .select(
          """SELECT max(delivered) last,count(case when delivered>=? then 1 end) n FROM contact_inbox WHERE kind!='remind'""",
          [day],
        )
        .single;
    final recent = stats['last'] as int?;
    final limited =
        (stats['n'] as int) >= cfg['limit']! ||
        recent != null && now - recent < cfg['gap']! * 3600000;
    final rows = _db.select(
      """SELECT r.*,p.name,p.model_id FROM contact_rules r JOIN partner_profiles p ON r.partner_id=p.id
    WHERE r.state='on' AND r.due<=? AND NOT EXISTS(SELECT 1 FROM contact_pauses WHERE partner_id=r.partner_id)
    AND NOT EXISTS(SELECT 1 FROM messages m WHERE m.session_id=r.session_id AND m.state='streaming')
    ORDER BY r.kind='remind' DESC,r.due,r.id""",
      [now],
    );
    for (final row in rows) {
      final sid = row['session_id'] as int;
      if (isRpSession(sid)) {
        _db.execute("UPDATE contact_rules SET state='skipped' WHERE id=?", [
          row['id'],
        ]);
        continue;
      }
      final kind = row['kind'];
      if (cfg[kind] != 1) continue;
      if (kind == 'follow') {
        final body = row['body'] as String;
        final late =
            now - (row['due'] as int) >
            const Duration(hours: 12).inMilliseconds;
        if (_muted(row['partner_id'] as int, _topic(body) ?? body) ||
            late ||
            _alreadyAnswered(row)) {
          _db.execute("UPDATE contact_rules SET state='skipped' WHERE id=?", [
            row['id'],
          ]);
          continue;
        }
      }
      if (kind != 'remind') {
        if (limited) continue;
        final last = _db.select(
          """SELECT i.seen,i.delivered FROM contact_inbox i JOIN messages m ON m.id=i.message_id
       JOIN sessions s ON s.id=m.session_id WHERE s.partner_id=? AND i.kind=? ORDER BY delivered DESC LIMIT 2""",
          [row['partner_id'], kind],
        );
        if (last.length == 2 &&
            last.every((r) => r['seen'] == 0) &&
            now - (last.first['delivered'] as int) < 48 * 3600000) {
          continue;
        }
      }
      return row;
    }
    return null;
  }

  // A rule can be edited in place while credentials or wording are pending.
  Record? pendingContact(Record expected, DateTime at) {
    final r = dueContact(at);
    return r != null &&
            const [
              'id',
              'kind',
              'due',
              'body',
              'model_id',
              'partner_id',
              'session_id',
              'period',
            ].every((k) => r[k] == expected[k])
        ? r
        : null;
  }

  Record? deliver(
    Record expected,
    DateTime at,
    String text,
  ) => _transaction(() {
    final r = pendingContact(expected, at);
    if (r == null || text.trim().isEmpty) return null;
    final now = at.millisecondsSinceEpoch;
    // Negative turn identifiers keep initiated messages separate from user/assistant pairs.
    _db.execute(
      """INSERT INTO messages(session_id,turn_id,role,body,state,created)
    SELECT ?,MIN(0,coalesce(min(turn_id),0))-1,'assistant',?,'complete',? FROM messages WHERE session_id=?""",
      [r['session_id'], text, now, r['session_id']],
    );
    final message = _db.lastInsertRowId;
    final reason =
        '${contactLabels[r["kind"]]} · ${r["origin"]} · ${localLabel(r["due"] as int)}';
    _db.execute(
      'INSERT INTO contact_inbox(message_id,rule_id,kind,reason,occurrence,delivered) VALUES(?,?,?,?,?,?)',
      [message, r['id'], r['kind'], reason, r['due'], now],
    );
    final days = r['period'] as int;
    if (days == 0) {
      _db.execute("UPDATE contact_rules SET state='sent' WHERE id=?", [
        r['id'],
      ]);
    } else {
      var next = DateTime.fromMillisecondsSinceEpoch(r['due'] as int);
      do {
        next = DateTime(
          next.year,
          next.month,
          next.day + days,
          next.hour,
          next.minute,
        );
      } while (!next.isAfter(at));
      _db.execute('UPDATE contact_rules SET due=? WHERE id=?', [
        next.millisecondsSinceEpoch,
        r['id'],
      ]);
    }
    return {...r, 'message_id': message, 'text': text, 'reason': reason};
  });
  void snooze(int message, DateTime at) {
    final row = _db
        .select(
          '''SELECT r.* FROM contact_rules r JOIN contact_inbox i ON i.rule_id=r.id WHERE i.message_id=?''',
          [message],
        )
        .firstOrNull;
    if (row == null) throw StateError('原提醒已删除。');
    schedule(
      row['partner_id'] as int,
      row['session_id'] as int,
      'remind',
      row['body'] as String,
      at.add(const Duration(minutes: 10)),
      origin: '稍后提醒',
    );
    _db.execute('UPDATE contact_inbox SET seen=1 WHERE message_id=?', [
      message,
    ]);
  }
}

String contactFallback(Record row) {
  final text = row['body'];
  return switch (row['kind']) {
    'remind' => '到约好的时间了，提醒你一下。\n$text',
    'follow' => '上次你提到「$text」，最近进展怎么样？',
    'hello' => '$text',
    'review' => '一起回顾一下吧。\n$text',
    _ => text as String,
  };
}
