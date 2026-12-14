part of 'store.dart';

const _insightSchema = '''
CREATE TABLE memory_events (
  memory_id INTEGER PRIMARY KEY REFERENCES memories ON DELETE CASCADE,
  message_id INTEGER REFERENCES messages ON DELETE SET NULL,
  kind TEXT NOT NULL, reason TEXT NOT NULL, event_day TEXT,
  confidence INTEGER NOT NULL, importance INTEGER NOT NULL, automatic INTEGER NOT NULL,
  related INTEGER REFERENCES memories ON DELETE SET NULL,
  domain TEXT NOT NULL
);
CREATE INDEX events_message ON memory_events(message_id);
CREATE TABLE memory_preferences (
  partner_id INTEGER PRIMARY KEY REFERENCES partners ON DELETE CASCADE,
  semantic INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE profile_versions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,partner_id INTEGER NOT NULL REFERENCES partners ON DELETE CASCADE,
  body TEXT NOT NULL, created INTEGER NOT NULL
);
''';

final credentialText = RegExp(
  r'密码|验证码|私钥|api[ _-]?key|token|sk-[a-z0-9]{10}|密钥|银行卡',
  caseSensitive: false,
);
final skipLearning = RegExp(r'别记|不要记|不用记|不许记|不要保存|不要记录');
bool allowAnalysis(String text) =>
    !skipLearning.hasMatch(text) &&
    !credentialText.hasMatch(text) &&
    !_privateText.hasMatch(text) &&
    !text.contains('\x60\x60\x60') &&
    !text.contains('~~~');
final _privateText = RegExp(
  r'敏感|隐私|私密|性取向|病|诊断|药物|过敏|住址|身份证|电话|手机|收入|生日|家庭|身体|医院|亲密|接吻|牵手|拥抱|约会|自残|抑郁|焦虑|[0-9]{7}',
);
final _imagined = RegExp(r'角色扮演|扮演|假设|如果|假如|幻想|小说|虚构|做梦|梦里|剧本|想象|设定中|剧情');
final _unsure = RegExp(
  r'或许|也许|大概|可能|不确定|好像|希望|打算|[?？]|还没|没能|没有|并非|不是|听说|据说|朋友|同事|他|她|将要|以后会',
);
final _event = RegExp(
  r'毕业|录取|考过|通过了|入职|离职|升职|转正|搬家|求婚|结婚|领证|旅行|第一次|首次|纪念日|约好了|约定|终于.{0,12}完成|拿到.{0,10}(证书|录取|奖)|认识.{0,8}(年|月|天)',
);
final _remember = RegExp(
  r'^(?:请|帮我|请帮我)?(?:记住(?:这件事)?|记一下|以后不要忘记|别忘了)[，,:：\s]*',
);
final _vague = RegExp(r'上次|以前|之前|那时|那天|曾经|前阵子|最近|有一天|过几天|当年|小时候|前几天');
String _normal(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'[\s，,。！!？?；;：:]'), '');
String _day(DateTime d) => d.toIso8601String().substring(0, 10);

// Calendar dates stay civil dates, while message timestamps are UTC epoch milliseconds.
String? eventDate(String text, DateTime at) {
  final absolute = RegExp(r'(?:(\d{4})[年/-])?(\d{1,2})[月/-](\d{1,2})[日号]?')
      .firstMatch(text);
  if (absolute != null) {
    final month = int.parse(absolute[2]!), day = int.parse(absolute[3]!);
    final year = int.tryParse(absolute[1] ?? '');
    final d = DateTime(year ?? 2000, month, day);
    if (d.day != day || d.month != month) return null;
    if (year != null) return _day(d);
    if (text.contains('去年') || text.contains('明年') || text.contains('今年')) {
      final y =
          at.year +
          (text.contains('去年')
              ? -1
              : text.contains('明年')
              ? 1
              : 0);
      final full = DateTime(y, month, day);
      return full.month == month ? _day(full) : null;
    }
    final recurring = RegExp(r'每年|生日|纪念日').hasMatch(text);
    return '${recurring ? "每年 " : ""}${_day(d).substring(5)}';
  }
  DateTime offset(int n) => DateTime(at.year, at.month, at.day + n);
  final week = RegExp(r'(上|下|这|本)(?:周|星期)([一二三四五六日天])?').firstMatch(text);
  if (week != null) {
    final monday =
        1 -
        at.weekday +
        (week[1] == '上'
            ? -7
            : week[1] == '下'
            ? 7
            : 0);
    if (week[2] == null) {
      return '${_day(offset(monday))} 至 ${_day(offset(monday + 6))}';
    }
    return _day(offset(monday + min(6, '一二三四五六日天'.indexOf(week[2]!))));
  }
  if (text.contains('明年这个时候')) {
    return _day(
      DateTime(
        at.year + 1,
        at.month,
        min(at.day, DateTime(at.year + 1, at.month + 1, 0).day),
      ),
    );
  }
  for (final entry in {
    '前天': -2,
    '昨天': -1,
    '昨晚': -1,
    '今天': 0,
    '今晚': 0,
    '明天': 1,
    '后天': 2,
  }.entries) {
    if (text.contains(entry.key)) return _day(offset(entry.value));
  }
  if (text.contains('上个月')) {
    return _day(DateTime(at.year, at.month - 1)).substring(0, 7);
  }
  if (text.contains('去年')) return (at.year - 1).toString();
  if (text.contains('明年')) return (at.year + 1).toString();
  return null;
}

typedef Insight = ({
  String body,
  String type,
  String label,
  String kind,
  String? day,
  String domain,
  int importance,
  int confidence,
  String reason,
  bool save,
});

List<Insight> extractInsights(
  String input,
  List<String> history,
  DateTime at, {
  List<dynamic> suggestions = const [],
}) {
  if (skipLearning.hasMatch(input) ||
      credentialText.hasMatch(input) ||
      input.length > 4000 ||
      input.contains('~~~') ||
      input.contains('\x60\x60\x60')) {
    return [];
  }
  final result = <Insight>[];
  final context = history.join('\n');
  final fiction =
      _imagined.hasMatch(input) ||
      (_imagined.hasMatch(context) && !input.contains('现实中'));
  for (final match in RegExp(r'[^。！？!?；;\r\n]+[。！？!?；;]?').allMatches(input)) {
    final raw = match.group(0)!.trim();
    final explicit = _remember.hasMatch(raw);
    final sentence = raw
        .replaceFirst(_remember, '')
        .replaceFirst(RegExp(r'[。！!；;]$'), '')
        .trim();
    if (sentence.length < 2 || sentence.length > 1200) continue;
    final fact = suggestMemory(explicit ? sentence : raw);
    final question = RegExp(r'[?？]|吗$').hasMatch(raw);
    final callback =
        question && sentence.contains('第一次') && context.contains('第一次');
    if (question && !callback && !explicit) continue;
    final schedule = RegExp(
      r'(下周|明天|明年|下星期|月\d+日).{0,16}(考|见面|面试|旅行|答辩|出发|演出|手术|看病|约会|生日|比赛|纪念日)',
    ).hasMatch(sentence);
    final event = schedule || _event.hasMatch(sentence);
    final together = RegExp(r'我们|咱们|和你|一起|认识|约定|纪念日').hasMatch(sentence);
    final remote = suggestions
        .whereType<Map>()
        .where(
          (s) =>
              s['quote'] == sentence &&
              s['importance'] is int &&
              (s['importance'] as int) >= 70 &&
              (s['importance'] as int) <= 100,
        )
        .firstOrNull;
    final repeated =
        context.split('\n').any((line) => _normal(line) == _normal(sentence)) &&
        sentence.length >= 8;
    if (!explicit &&
        !event &&
        fact == null &&
        remote == null &&
        !repeated &&
        !RegExp(r'最大的愿望|一直想|我保证|我承诺|对我很重要|永远不会忘|我特别在意|我的目标')
            .hasMatch(sentence)) {
      continue;
    }
    final sensitive =
        _privateText.hasMatch(input) || remote?['sensitive'] == true;
    final domain = fiction
        ? '虚构'
        : schedule
        ? '未来计划'
        : together
        ? '伙伴叙事'
        : '个人';
    String body = fact?.body ?? sentence;
    final exam = RegExp(r'考试|考研|驾照|面试|答辩|四六级').allMatches(context).lastOrNull;
    if (exam != null &&
        sentence.contains('通过了') &&
        !sentence.contains(exam[0]!)) {
      body = '${exam[0]} · $sentence';
    }
    final date = eventDate(sentence, at);
    final missingYear = date != null && RegExp(r'^\d\d-\d\d$').hasMatch(date);
    final unclear =
        missingYear ||
        _vague.hasMatch(sentence) ||
        date == null && RegExp(r'\d+月\d+|上周|某天|那年').hasMatch(sentence);
    final vagueGoal =
        sentence.contains('通过了') && !RegExp(r'考|驾照|面试|答辩').hasMatch(body);
    final concrete = RegExp(
      r'^(?:(?:今天|昨天|前天|刚刚|终于|我|我们|咱们|和你|一起|[，, ])+)(?:毕业了|入职了|升职了|转正了|考过了|通过了|拿到了.{1,12}证书|第一次.{1,40}|首次.{1,40})',
    ).hasMatch(sentence);
    final uncertain =
        unclear ||
        fiction ||
        vagueGoal ||
        _unsure.hasMatch(raw) ||
        question ||
        RegExp(r'下周|明天|明年|预计|还要|想要|我要|计划|准备去|将会|即将').hasMatch(raw);
    final confident =
        !uncertain && (concrete || explicit || fact != null && repeated);
    final score = explicit
        ? 100
        : event
        ? 92
        : remote != null
        ? remote['importance'] as int
        : repeated
        ? 82
        : 65;
    final confidence = uncertain
        ? 48
        : confident
        ? 95
        : 76;
    final save = score >= 80 && confidence >= 90 && !sensitive;
    final kind = fiction
        ? '虚构情节'
        : schedule
        ? '未来安排'
        : event
        ? (together ? '关系里程碑' : '个人事件')
        : explicit
        ? '明确要求'
        : fact?.type ?? '重要话语';
    result.add((
      body: body,
      type:
          fact?.type ??
          (event && together
              ? '关系里程碑'
              : event
              ? '基本信息'
              : '重要语句'),
      label: fact?.label ?? '',
      kind: kind,
      day:
          date ??
          (concrete && !uncertain && RegExp(r'刚刚|终于').hasMatch(sentence)
              ? _day(at)
              : null),
      domain: domain,
      importance: score,
      confidence: confidence,
      reason: sensitive
          ? '敏感信息，需本人确认'
          : fiction
          ? '包含假设或角色扮演，不作为现实经历'
          : unclear
          ? '时间不明确，请核对'
          : vagueGoal
          ? '目标尚不明确，请补充'
          : explicit
          ? '用户明确要求记住'
          : repeated
          ? '多次提及'
          : event
          ? '提到重要经历或约定'
          : remote != null
          ? '模型结合近期对话建议，需核对'
          : '可能长期有效',
      save: save,
    ));
    if (result.length >= 6) break;
  }
  return result;
}

extension SmartMemory on Store {
  bool semanticEnabled(int id) =>
      _db.select('SELECT semantic FROM memory_preferences WHERE partner_id=?', [
        id,
      ]).firstOrNull?['semantic'] ==
      1;
  int analysisRevision(int id) =>
      _db.select('SELECT revision FROM memory_preferences WHERE partner_id=?', [
            id,
          ]).firstOrNull?['revision']
          as int? ??
      0;
  void setSemantic(int id, bool on) => _db.execute(
    '''INSERT INTO memory_preferences(partner_id,semantic,revision) VALUES(?,?,1)
  ON CONFLICT(partner_id) DO UPDATE SET semantic=excluded.semantic,revision=revision+1''',
    [id, on ? 1 : 0],
  );
  void invalidateInsights(int id) => setSemantic(id, semanticEnabled(id));
  List<Record> profiles(int id) => _db.select(
    'SELECT * FROM profile_versions WHERE partner_id=? ORDER BY id DESC',
    [id],
  );
  void saveProfile(int id, String body) {
    if (body.length > 800) throw ArgumentError();
    _db.execute(
      'INSERT INTO profile_versions(partner_id,body,created) VALUES(?,?,?)',
      [id, body.trim(), _now],
    );
  }

  void _markPrivate(int id, int? source) {
    _db.execute(
      "INSERT OR IGNORE INTO memory_events(memory_id,message_id,kind,reason,confidence,importance,automatic,domain) VALUES(?,?,'候选','来自聊天，等待确认',70,70,0,'个人')",
      [id, source],
    );
  }

  List<String> recentInputs(int partner, Turn turn) => _db
      .select(
        '''
  SELECT m.body FROM messages m JOIN sessions s ON s.id=m.session_id
  WHERE s.partner_id=? AND s.id=? AND m.id<? AND m.role='user'
  ORDER BY m.id DESC LIMIT 4''',
        [partner, turn.sessionId, turn.userId],
      )
      .reversed
      .map((r) => r['body'] as String)
      .toList();

  void learn(
    int partner,
    Turn turn, {
    List<dynamic> suggestions = const [],
  }) => _transaction(() {
    final src = _db
        .select(
          '''SELECT u.body,u.created FROM messages u JOIN sessions s ON s.id=u.session_id
      JOIN messages a ON a.session_id=s.id AND a.turn_id=u.turn_id AND a.role='assistant' AND a.state='complete'
      WHERE u.id=? AND s.id=? AND s.partner_id=? AND u.role='user' AND a.id=?''',
          [turn.userId, turn.sessionId, partner, turn.assistantId],
        )
        .firstOrNull;
    if (src == null) return;
    final facts = extractInsights(
      src['body'] as String,
      recentInputs(partner, turn),
      DateTime.fromMillisecondsSinceEpoch(src['created'] as int),
      suggestions: suggestions,
    );
    if (facts.isEmpty) return;
    final existing = List<Record>.of(
      availableMemories(
        partner,
        includePending: true,
      ).where((r) => r['partner_id'] == partner),
    );
    for (final f in facts) {
      final duplicate = existing
          .where(
            (r) =>
                _normal(r['body'] as String) == _normal(f.body) &&
                (f.day == null ||
                    r['event_day'] == null ||
                    r['event_day'] == f.day),
          )
          .firstOrNull;
      if (duplicate != null &&
          ((duplicate['evidence_id'] ?? duplicate['source_id']) !=
                  turn.userId ||
              duplicate['state'] != 'pending')) {
        continue;
      }
      final conflict =
          f.label.isNotEmpty &&
          existing.any(
            (r) =>
                r['id'] != duplicate?['id'] &&
                r['label'] == f.label &&
                r['state'] == 'confirmed',
          );
      final related = existing
          .where(
            (r) =>
                r['state'] == 'confirmed' &&
                (f.label.isNotEmpty && r['label'] == f.label ||
                    RegExp(r'[\u4e00-\u9fff]{2,6}')
                        .allMatches(f.body)
                        .any((m) => (r['body'] as String).contains(m[0]!))),
          )
          .firstOrNull;
      final auto = f.save && !conflict && suggestions.isEmpty;
      final id = duplicate?['id'] as int?;
      if (id == null) {
        _db.execute(
          'INSERT INTO memories(partner_id,type,label,body,state,created,updated) VALUES(?,?,?,?,?,?,?)',
          [
            partner,
            f.type,
            f.label,
            f.body,
            auto ? 'confirmed' : 'pending',
            _now,
            _now,
          ],
        );
      } else if (auto) {
        _db.execute(
          "UPDATE memories SET state='confirmed' WHERE id=? AND partner_id=?",
          [id, partner],
        );
      }
      final saved = id ?? _db.lastInsertRowId;
      _db.execute(
        '''INSERT OR REPLACE INTO memory_events(memory_id,message_id,kind,reason,event_day,confidence,importance,automatic,related,domain)
        VALUES(?,?,?,?,?,?,?,?,?,?)''',
        [
          saved,
          turn.userId,
          f.kind,
          conflict ? '存在同标签旧值，请核对' : f.reason,
          f.day,
          f.confidence,
          f.importance,
          auto ? 1 : 0,
          related?['id'],
          f.domain,
        ],
      );
      if (id == null) {
        existing.add({
          'id': saved,
          'label': f.label,
          'body': f.body,
          'state': auto ? 'confirmed' : 'pending',
        });
      }
    }
  });
}
