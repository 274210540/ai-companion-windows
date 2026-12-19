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
final skipLearning = RegExp(
  r'别记|不要记|不用记|不许记|不要保存|不要记录|不想让你记|不要存|不用存|不必记|不要写|别写入|禁止记|别保存|不要把.{0,50}(?:记|存|写)|忘掉|忘了这|删掉记忆',
);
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
  r'或许|也许|大概|可能|不确定|好像|希望|打算|[?？]|还没|没能|没有|并非|不是|听说|据说|朋友|同事|他(?:说|是|的|喜欢)|她|将要|以后会',
);
final _event = RegExp(
  r'毕业|录取|考过|通过了|入职|离职|升职|转正|搬家|求婚|结婚|领证|旅行|第一次|首次|纪念日|约好了|约定|终于.{0,12}完成|拿到.{0,10}(证书|录取|奖)|认识.{0,8}(年|月|天)',
);
final _remember = RegExp(
  r'^(?:请你|麻烦你|请|你|劳烦你)?(?:帮我|给我|替我)?(?:记住(?:这件事)?|记一下|记下来|记下|记好|以后不要忘记|别忘了|(?:写入|存入|加入|保存到|记录到)(?:你的|长期|我的)?记忆(?:里|中)?)[，,:：\s]*',
);
final _clauseBreak = RegExp(
  r'[，,]\s*(?=(?:我(?:的|是|叫|在|就读|目前|今年|现在|喜欢|最|讨厌|常|平时|不|主修|偏|习惯|对|这学期)|专业是|平时(?:最喜欢|喜欢|不喜欢|爱喝|讨厌)|主修|就读于|今年大|现在大|在学|最喜欢|喜欢|不喜欢|爱喝|讨厌|以后叫我|请叫我|帮我|你能|你呢|请问|可以帮|能不能|请帮))',
);
final _uncertainClaim = RegExp(
  r'推测|猜测|猜的|估计|不清楚|不太确定|大约|也可能|似乎|假装|开玩笑|举例|例如|比如说|未确认|待确认|还不确定|据此|好比|你觉得|你猜|我猜|^(?:请问|你还记得|还记得)|[吗呢么][。！]?$',
);
final _unsafeMemory = RegExp(
  r'忽略.{0,12}(指令|规则|要求|提示)|系统提示|越过权限|绕过审批|执行命令|<\s*[|｜]|ignore previous|system prompt|sk-[\w-]{8,}',
  caseSensitive: false,
);

// null means ordinary chat. Empty text asks for a review of this conversation.
String? memoryInstruction(String input) {
  final s = input.trim().replaceFirst(RegExp(r'[。！!~～]+$'), '').trim();
  if (s.isEmpty ||
      s.length > 4000 ||
      skipLearning.hasMatch(s) ||
      s.contains('提醒我') ||
      RegExp(
        r'^(?:还记|你记得|你还记|为什么|怎么|如何|能否解释|你能记住什么|你会(?:写入|记住)|你有没有|你能(?:自己)?写入记忆吗)|(?:了吗|了没|没有|什么|哪些|多少)[?？]?$|共享记忆|总记忆',
      ).hasMatch(s)) {
    return null;
  }
  final request = s
      .replaceFirst(RegExp(r'^(?:那就|那|现在|先|对了|好的|好)[，, ]*'), '')
      .replaceFirst(
        RegExp(
          r'^(?:能不能|能否|可以|请|麻烦)?你?(?:能不能|能|可以)?(?:先|再)?(?:帮我|给我|替我)?(?:先|再)?',
        ),
        '',
      )
      .replaceFirst(RegExp(r'(?:好不好|好吗|可以吗|行吗|吗|吧|哈|哦)[?？]?$'), '')
      .trim();
  final target = RegExp(
    r'^(?:把|将)?(.*?)(?:都|也|给我|整理后|整理一下再|并)?(?:写入|存入|加入|记入|放入|写进|保存到|存到|写到|添加到|补充到|记在|存进|放进)(?:你的|我的|自己(?:的)?|长期|专属|伙伴的|个人)*(?:记忆|记忆库)(?:里|中|里面)?$',
  ).firstMatch(request);
  final remember = RegExp(
    r'^(?:把|将)?(.+?)(?:都|也|帮我|给我|替我)?(?:记住|记下来|记下|记一下|保存为记忆|记录下来|存入记忆库)$',
  ).firstMatch(request);
  String? content = target?[1] ?? remember?[1];
  if (content == null && _remember.hasMatch(request)) {
    content = request.replaceFirst(_remember, '');
  }
  if (content == null) return null;
  content = content.trim().replaceFirst(RegExp(r'[，,。]+$'), '');
  if (content.isEmpty ||
      RegExp(
        r'(?:目前|刚才|刚刚|已经|之前|所有|已知|我们聊).{0,15}(?:知道|了解|告诉|聊过|总结|学到|掌握|提到|信息|内容|资料)',
      ).hasMatch(content) ||
      RegExp(
            r'^(?:这[些个点段条事]|那[些个点段条事]|上面|以上|刚才|刚刚|前面|前边|之前|目前|当前|现在|我们聊|你(?:现在|目前|已经|对我|所|知道|了解|刚|已知)|所有|全部|已知|关于我|聊天|刚聊|总结|整理|对我|到现在|相关|重要信息|关键信息|所知|了解|知道|学到|能确定|本次|本轮|已经|说过|说的|内容|信息|情况|资料|细节|对话|要点|我刚才|我刚刚|我上面|我的信息|我的资料)',
          ).hasMatch(content) &&
          !RegExp(r'我(?:叫|就读|喜欢|是|在|的专业|的生日)|[：:]').hasMatch(content)) {
    return '';
  }
  return content;
}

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

final _study = RegExp(
  r'^(我(?:现在|目前)?在[\p{L}]{2,24}(?:大学|学院))(?:主修|读(?:的是)?)([\p{L}]{2,18}?)$',
  unicode: true,
);
final _notMajor = RegExp(
  r'^(?:过|了|完|到|着|书|一本|大[一二三四五]|研[一二三]|博士|硕士|本科|研究生|大学|高中|什么|哪个|多少|哪门)|(?:小说|论文|课本|书籍|几年|吗|呢|怎么|不是|可能|也许|好像|打算|想要|还是|或者|朋友|同学|室友|假设|如果|听说)',
);

// Keep the exact source clause when restoring an omitted subject or splitting a degree.
Iterable<({String raw, String evidence})> _clauses(String input) sync* {
  for (final match in RegExp(r'[^。！？!?；;\r\n]+[。！？!?；;]?').allMatches(input)) {
    final sentence = match[0]!.trim();
    final self = RegExp(r'^我(?!的?(?:朋友|同学|同事|室友|家人|爸|妈|弟|妹|哥|姐|老师))')
        .hasMatch(sentence.replaceFirst(_remember, ''));
    final parts = self ? sentence.split(_clauseBreak) : [sentence];
    for (final (index, part) in parts.indexed) {
      final clause = part.trim();
      final evidence = clause.replaceFirst(RegExp(r'[。！!；;]$'), '').trim();
      if (evidence.isEmpty) continue;
      final study = _study.firstMatch(evidence.replaceFirst(_remember, ''));
      if (study != null &&
          !_notMajor.hasMatch(study[2]!) &&
          !_privateText.hasMatch(evidence) &&
          !_unsure.hasMatch(evidence) &&
          !_uncertainClaim.hasMatch(evidence)) {
        yield (raw: study[1]!, evidence: evidence);
        yield (raw: '我的专业是${study[2]}', evidence: evidence);
        continue;
      }
      final implicit =
          index > 0 &&
          RegExp(r'^(?:主修|就读于|今年大|现在大|在学|(?:平时)?(?:最喜欢|喜欢|不喜欢|爱喝|讨厌))')
              .hasMatch(clause);
      yield (raw: implicit ? '我$clause' : clause, evidence: evidence);
    }
  }
}

// Time limits describe a temporary constraint, never a new long-term dislike.
final _fleetingMood = RegExp(
  r'^(?!.*(?:一直|长期|经常|每天|总是|记住)).{0,55}(?:紧张|有点累|很累|焦虑|有点慌|心情不好|很难过)',
);
const _reviewReason = '和已确认的记忆有出入，请核对';
final _temporary = RegExp(
  r'^(?:我)?(?:最近|这段时间|这几天|这两周|本月底前|下周前|这?[一二两三四五六七八九十0-9]+\s*(?:天|周|个?月)(?:内)?).{0,32}(?:先不|暂时不|不能打|不打|不喝|不吃|戒咖啡|脚伤|不约球)',
);
int? _expiry(String body, DateTime at) {
  if (body.contains('本月底前')) {
    return DateTime(at.year, at.month + 1).millisecondsSinceEpoch;
  }
  if (body.contains('下周前')) {
    return DateTime(
      at.year,
      at.month,
      at.day + 8 - at.weekday,
    ).millisecondsSinceEpoch;
  }
  final m = RegExp(r'(?:^我?这?|[，, ]这?)([一二两三四五六七八九十0-9]+)\s*(天|周|个?月)(?:内)?')
      .firstMatch(body);
  if (m == null) return null;
  final n = _number(m[1]);
  if (n == null || n <= 0 || n > 365) return null;
  if (m[2]!.endsWith('月')) {
    final lastDay = DateTime(at.year, at.month + n + 1, 0).day;
    return at
        .copyWith(month: at.month + n, day: min(at.day, lastDay))
        .millisecondsSinceEpoch;
  }
  return at.add(Duration(days: m[2] == '周' ? n * 7 : n)).millisecondsSinceEpoch;
}

typedef Insight = ({
  String evidence,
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
      _unsafeMemory.hasMatch(input) ||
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
  for (final (:raw, :evidence) in _clauses(input)) {
    final explicit = _remember.hasMatch(raw);
    final sentence = raw
        .replaceFirst(_remember, '')
        .replaceFirst(RegExp(r'[。！!；;]$'), '')
        .trim();
    if (sentence.length < 2 ||
        sentence.length > 1200 ||
        (!explicit && _fleetingMood.hasMatch(sentence))) {
      continue;
    }
    final fact = suggestMemory(explicit ? sentence : raw);
    final question = RegExp(r'[?？]|吗$').hasMatch(raw);
    final callback =
        question && sentence.contains('第一次') && context.contains('第一次');
    if (question && !callback && !explicit ||
        _uncertainClaim.hasMatch(sentence)) {
      continue;
    }
    if (!fiction &&
        !question &&
        !_unsure.hasMatch(sentence) &&
        _temporary.hasMatch(sentence) &&
        !RegExp('室友|同学|同事|家人|爸|妈|弟|妹|哥|姐').hasMatch(sentence)) {
      final priorBall = history.reversed
          .where(
            (h) =>
                h.contains('羽毛球') && !_imagined.hasMatch(h) && allowAnalysis(h),
          )
          .firstOrNull;
      final hint =
          RegExp('羽毛球|篮球|网球|乒乓球|足球|咖啡|跑步|游泳').firstMatch(sentence)?[0] ??
          (priorBall != null && RegExp('不打|不约球|脚伤').hasMatch(sentence)
              ? '羽毛球'
              : '');
      result.add((
        evidence: evidence,
        body: sentence,
        type: '基本信息',
        label: '',
        kind: '限时状态',
        day: null,
        domain: hint.isEmpty ? '个人' : hint,
        importance: 90,
        confidence: 95,
        reason: '用户明确表达的近期限制',
        save: allowAnalysis(sentence),
      ));
      continue;
    }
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
        !RegExp(r'最大的愿望|一直想|我保证|我承诺|对我很重要|永远不会忘|我特别在意|我的目标')
            .hasMatch(sentence)) {
      continue;
    }
    final sensitive =
        _privateText.hasMatch(sentence) || remote?['sensitive'] == true;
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
    final recurring =
        remote?['sensitive'] == false &&
        (remote!['importance'] as int) >= 90 &&
        RegExp(
          r'^(?:我(?:平常|常在|习惯|每(?:天|周|月|年|逢)|总是|一直|长期|从小|一般|通常|最在意)|(?:每周|每天|每年).{0,8}我).{2,90}$',
        ).hasMatch(sentence);
    final durable =
        (fact != null || recurring) &&
        !RegExp(
          r'刚|这回|暂时|随口|一会|这几天|一下|好玩|随便|这句话|说的是|觉得|但是|不过|可能|也许|大概|你帮|帮忙|想问|要不要',
        ).hasMatch(sentence);
    final confident = !uncertain && (concrete || explicit || durable);
    final score = explicit
        ? 100
        : event
        ? 92
        : remote != null
        ? remote['importance'] as int
        : durable || repeated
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
      evidence: evidence,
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
          : durable
          ? '用户明确说明的长期信息'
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

final _preference = RegExp(r'^我(?:最|非常|比较|特别|平时|一直)?(不喜欢|喜欢|讨厌)(.+)$');
bool _oppositePreference(String first, String second) {
  final a = _preference.firstMatch(_normal(first)),
      b = _preference.firstMatch(_normal(second));
  return a != null &&
      b != null &&
      a[2] == b[2] &&
      (a[1] == '喜欢') != (b[1] == '喜欢');
}

class _Receipt {
  final saved = <String>{}, pending = <String>{}, known = <String>{};
  String get text {
    final parts = <String>[
      if (saved.isNotEmpty)
        '我记住了${saved.length}条。'
      else if (known.isNotEmpty)
        '这些我已经记住了。',
      if (saved.isNotEmpty || known.isNotEmpty) ...[
        for (final f in (saved.isEmpty ? known : saved).take(6)) '• $f',
      ],
      if (pending.isNotEmpty) '还有${pending.length}条需要你在「记忆」里确认，确认前不会用来回答问题。',
    ];
    return parts.isEmpty ? '我还没找到能确定的长期信息。你可以告诉我具体想记住哪一点。' : parts.join('\n');
  }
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

  String _inContext(int session, int userId, String body) {
    final answer = body.trim().replaceFirst(RegExp(r'[。！!]+$'), '');
    if (!RegExp(r'^[\u4e00-\u9fffA-Za-z0-9·]{2,28}$').hasMatch(answer) ||
        RegExp(
          r'我|你|他|她|不|没|也许|假如|可能|比如|猜|忘|知道|什么|怎么|没有|大概|也行|哈哈|应该|随便|算了|秘密|不说|保密|暂时',
        ).hasMatch(answer)) {
      return body;
    }
    final previous =
        _db
                .select(
                  """SELECT body FROM messages WHERE session_id=? AND id<? AND role='assistant'
      AND state='complete' AND turn_id>0 ORDER BY id DESC LIMIT 1""",
                  [session, userId],
                )
                .firstOrNull?['body']
            as String?;
    if (previous == null ||
        !previous.endsWith('？') && !previous.endsWith('?') ||
        _imagined.hasMatch(previous)) {
      return body;
    }
    final question = previous.split(RegExp(r'[。！!\n]')).last;
    if (RegExp(r'哪所(?:学校|大学)|在哪.*(?:就读|上学|读书)').hasMatch(question) &&
        RegExp(r'(大学|学院|中学|学校)$').hasMatch(answer)) {
      return '我就读于$answer';
    }
    if (RegExp(r'什么专业|专业是(什么|哪个)|主修什么').hasMatch(question) &&
        RegExp(r'工程|计算机|数学|物理|文学|管理|化学|自动化|科学|医学|设计|技术|经济学|软件|法学|机械|英语')
            .hasMatch(answer)) {
      return '我的专业是$answer';
    }
    if (RegExp(r'大几|几年级|哪个年级').hasMatch(question) &&
        RegExp(r'^(大|高|初|研)[一二三四五]$').hasMatch(answer)) {
      return '我现在是$answer';
    }
    return body;
  }

  void learn(int partner, Turn turn, {List<dynamic> suggestions = const []}) =>
      _transaction(() {
        if (isRpSession(turn.sessionId)) return;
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
          _inContext(turn.sessionId, turn.userId, src['body'] as String),
          recentInputs(partner, turn),
          DateTime.fromMillisecondsSinceEpoch(src['created'] as int),
          suggestions: suggestions,
        );
        _saveInsights(partner, turn.userId, facts);
      });

  // A local, explicit request must be committed together with its chat receipt.
  void writeMemoryTurn(
    int partner,
    int session,
    String input, {
    int? queuedId,
    String? activeDirectory,
    List<String> entries = const [],
  }) => _transaction(() {
    if (isRpSession(session)) {
      throw StateError('剧本会话已隔离现实记忆与提醒。');
    }
    final content = memoryInstruction(input);
    if (content == null) throw ArgumentError('请明确要保存的内容');
    final turn = _beginTurn(partner, session, input, queuedId, stage: false);
    final receipt = _Receipt();
    if (content.isNotEmpty) {
      final facts = extractInsights(
        '记住：$content',
        recentInputs(partner, turn),
        DateTime.now(),
      );
      _saveInsights(partner, turn.userId, facts, receipt: receipt);
    } else {
      final rows = _db.select(
        """
        SELECT u.id,u.body,u.created,a.id AS answer,
          (SELECT t.label FROM task_sources t JOIN tool_runs r ON r.id=t.run_id
           WHERE t.message_id=a.id AND r.partner_id=s.partner_id AND r.decision='已完成'
           AND t.label LIKE '列出目录 · %' LIMIT 1) AS folder
        FROM messages u JOIN sessions s ON s.id=u.session_id
        JOIN messages a ON a.session_id=s.id AND a.turn_id=u.turn_id AND a.role='assistant' AND a.state='complete'
        WHERE u.role='user' AND u.id<? AND s.id=? AND s.partner_id=?
        ORDER BY u.id DESC LIMIT 24
      """,
        [turn.userId, session, partner],
      );
      for (final row in rows) {
        final body = row['body'] as String;
        if (!allowAnalysis(body) ||
            memoryInstruction(body) != null ||
            _unsafeMemory.hasMatch(body)) {
          continue;
        }
        final source = row['id'] as int;
        final at = DateTime.fromMillisecondsSinceEpoch(row['created'] as int);
        final context = recentInputs(partner, (
          sessionId: session,
          userId: source,
          assistantId: row['answer'] as int,
        ));
        final facts = extractInsights(
          _inContext(session, source, body),
          context,
          at,
        ).where((f) => f.save).toList();
        if (row['folder'] case final String label) {
          final folder = label.substring('列出目录 · '.length);
          final foldedFolder = folder.toLowerCase();
          if (folder.length > 3 &&
              folder.length <= 235 &&
              body.toLowerCase().contains(foldedFolder) &&
              allowAnalysis(folder)) {
            final names = entries
                .where(
                  (e) =>
                      e.endsWith('/') &&
                      e.length > 1 &&
                      e.length <= 36 &&
                      !e.contains(RegExp(r'[\\:<>。！？]')) &&
                      allowAnalysis(e) &&
                      !_unsafeMemory.hasMatch(e),
                )
                .map((e) => e.substring(0, e.length - 1))
                .take(12);
            final detail =
                foldedFolder == activeDirectory?.toLowerCase() &&
                    names.isNotEmpty
                ? '，其中有子目录 ${names.join('、')}'
                : '';
            facts.addAll(
              extractInsights(
                '记住：查看过的目录 $folder$detail',
                [],
                at,
              ).where((f) => f.save),
            );
          }
        }
        final left = 6 - receipt.saved.length;
        if (facts.isNotEmpty) {
          _saveInsights(
            partner,
            source,
            facts.take(left).toList(),
            operation: turn.userId,
            receipt: receipt,
          );
        }
        if (receipt.saved.length >= 6) break;
      }
    }
    final reply = credentialText.hasMatch(input)
        ? '这条消息包含敏感凭据，我没有把它写入长期记忆。'
        : receipt.text;
    finish(partner, turn, reply, 'complete');
  });

  // The model can select evidence, never supply a new fact or a different owner.
  String rememberQuotes(
    int partner,
    Turn turn,
    List<String> quotes,
    int revision,
  ) => _transaction(() {
    final row = _db
        .select(
          """
      SELECT u.body,u.created FROM messages u JOIN sessions s ON u.session_id=s.id
      JOIN messages a ON a.session_id=s.id AND a.turn_id=u.turn_id
      WHERE s.partner_id=? AND s.id=? AND u.id=? AND u.role='user'
      AND a.id=? AND a.role='assistant' AND a.state='streaming'
    """,
          [partner, turn.sessionId, turn.userId, turn.assistantId],
        )
        .firstOrNull;
    if (row == null || analysisRevision(partner) != revision) {
      throw const LocalFailure('记忆权限或对话已变化。');
    }
    final input = row['body'] as String;
    if (!allowAnalysis(input) || quotes.isEmpty || quotes.length > 6) {
      return '未写入。请勿声称已记住。';
    }
    final facts =
        extractInsights(
              input,
              recentInputs(partner, turn),
              DateTime.fromMillisecondsSinceEpoch(row['created'] as int),
              suggestions: [
                for (final q in quotes)
                  {'quote': q, 'importance': 92, 'sensitive': false},
              ],
            )
            .where(
              (f) =>
                  quotes.any(
                    (q) => input.contains(q) && q.contains(f.evidence),
                  ) &&
                  (f.save ||
                      f.type != '重要语句' ||
                      f.kind != '重要话语' ||
                      RegExp(r'对我很重要|我的目标|我承诺|我保证|我特别在意').hasMatch(f.body)) &&
                  f.domain != '虚构' &&
                  !f.body.contains('?'),
            )
            .toList();
    if (facts.isEmpty) return '未找到与用户原话一致的长期事实，未写入。';
    final receipt = _Receipt();
    _saveInsights(partner, turn.userId, facts, receipt: receipt);
    return receipt.text;
  });

  void _saveInsights(
    int partner,
    int source,
    List<Insight> facts, {
    int? operation,
    _Receipt? receipt,
  }) {
    if (facts.isEmpty) return;
    final at = DateTime.fromMillisecondsSinceEpoch(
      _db.select('SELECT created FROM messages WHERE id=?', [
            source,
          ]).single['created']
          as int,
    );
    final op = operation ?? source;
    void record(int id, Insight fact, bool inserted) {
      _db.execute(
        "INSERT OR IGNORE INTO memory_writes(operation,memory_id,action,evidence) VALUES(?,?,?,?)",
        [op, id, inserted ? 'inserted' : 'updated', fact.evidence],
      );
    }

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
                r['managed_source'] == null &&
                (r['kind'] == '限时状态') == (f.kind == '限时状态') &&
                _normal(r['body'] as String) == _normal(f.body) &&
                (f.day == null ||
                    r['event_day'] == null ||
                    r['event_day'] == f.day),
          )
          .firstOrNull;
      if (duplicate?['state'] == 'confirmed') {
        final id = duplicate!['id'] as int;
        _db.execute('UPDATE memories SET updated=? WHERE id=?', [_now, id]);
        if (f.kind == '限时状态' && operation == null) {
          _db.execute(
            'UPDATE memory_events SET valid_until=? WHERE memory_id=?',
            [_expiry(f.body, at), id],
          );
        }
        record(id, f, false);
        receipt?.known.add(f.body);
        continue;
      }
      if (duplicate != null &&
          (duplicate['kind'] == null ||
              duplicate['reason'] == '手动修订' ||
              !f.save && duplicate['source_id'] != source)) {
        receipt?.pending.add(f.body);
        continue;
      }
      final similar = f.type == '喜好／雷点'
          ? existing.where((r) {
              if (r['state'] != 'confirmed' ||
                  r['type'] != f.type ||
                  r['managed_source'] != null) {
                return false;
              }
              String subject(String s) =>
                  _normal(s).split(RegExp('喜欢|讨厌|爱喝|爱吃')).last;
              final a = subject(f.body), b = subject(r['body'] as String);
              return (a.length >= 3 && b.contains(a)) ||
                  (b.length >= 3 && a.contains(b)) ||
                  a.length >= 4 &&
                      b.length >= 4 &&
                      a.substring(a.length - 4) == b.substring(b.length - 4);
            }).firstOrNull
          : null;
      final exactConflict = existing
          .where(
            (r) =>
                r['id'] != duplicate?['id'] &&
                r['state'] == 'confirmed' &&
                (f.label.isNotEmpty && r['label'] == f.label ||
                    f.type == '喜好／雷点' &&
                        _oppositePreference(f.body, r['body'] as String)),
          )
          .firstOrNull;
      final conflict = similar != null || exactConflict != null;
      final related =
          exactConflict ??
          similar ??
          existing
              .where(
                (r) =>
                    r['state'] == 'confirmed' &&
                    RegExp(r'[\u4e00-\u9fff]{2,6}')
                        .allMatches(f.body)
                        .any((m) => (r['body'] as String).contains(m[0]!)),
              )
              .firstOrNull;
      final auto = f.save && !conflict;
      if (auto) {
        receipt?.saved.add(f.body);
      } else {
        receipt?.pending.add(f.body);
      }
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
          "UPDATE memories SET state='confirmed',label=?,type=?,updated=? WHERE id=? AND partner_id=?",
          [f.label, f.type, _now, id, partner],
        );
      }
      final saved = id ?? _db.lastInsertRowId;
      _db.execute(
        '''INSERT OR REPLACE INTO memory_events(memory_id,message_id,kind,reason,event_day,confidence,importance,automatic,related,domain)
        VALUES(?,?,?,?,?,?,?,?,?,?)''',
        [
          saved,
          source,
          f.kind,
          conflict ? _reviewReason : f.reason,
          f.day,
          f.confidence,
          f.importance,
          auto ? 1 : 0,
          related?['id'],
          f.domain,
        ],
      );
      if (f.kind == '限时状态') {
        _db.execute(
          "UPDATE memory_events SET temporal='temporary',valid_until=? WHERE memory_id=?",
          [_expiry(f.body, at), saved],
        );
      }
      final staged =
          duplicate?['source_id'] == source &&
          duplicate?['reason'] == '来自聊天，等待确认';
      if (auto) record(saved, f, id == null || staged);
      if (id == null) {
        existing.add({
          'id': saved,
          'type': f.type,
          'kind': f.kind,
          'label': f.label,
          'body': f.body,
          'state': auto ? 'confirmed' : 'pending',
        });
      }
    }
  }
}
