typedef CandidateFact = ({String type, String label, String body});

final _durableFacts = <(RegExp, String, String)>[
  (
    RegExp(
      r'^(?:(?:以后|今后|平时)(?:就)?|你(?:可以|以后)|请|我希望你|我想让你)?叫我[\p{L}\p{N}· _-]{1,24}$',
      unicode: true,
    ),
    '基本信息',
    '称呼',
  ),
  (RegExp(r'^(?:我的(?:昵称|小名|网名)是).{1,32}$'), '基本信息', '称呼'),
  (RegExp(r'^(?:我的?生日|我们的纪念日)(?:是|在).{2,48}$'), '关系里程碑', ''),
  (RegExp(r'^(?:我们|我和你|咱们)第一次.{3,100}$'), '共同经历', ''),
  (
    RegExp(
      r'^(?:平时)?我(?:平时|从小|一直|最|特别|非常|比较)?(?:喜欢|不喜欢|讨厌|爱吃|爱喝|爱听|爱看|不爱吃|不爱喝|不吃|不喝).{1,88}$',
    ),
    '喜好／雷点',
    '',
  ),
  (RegExp(r'^我对.{1,40}过敏$'), '喜好／雷点', ''),
  (RegExp(r'^请(?:别|不要)(?:再)?(?:叫我|提起|讨论).{1,60}$'), '喜好／雷点', ''),
];

CandidateFact? suggestMemory(String input) {
  if (input.length > 2400 || input.contains('```') || input.contains('~~~')) {
    return null;
  }
  for (final part in RegExp(r'[^。！？!?；;\r\n]+[。！？!?；;]?').allMatches(input)) {
    final sentence = part.group(0)!.trim();
    if (sentence.endsWith('?') || sentence.endsWith('？')) continue;
    final body = sentence
        .replaceFirst(RegExp(r'^(?:对了|顺便说一下)[，,:：\s]*'), '')
        .replaceFirst(RegExp(r'[。！!；;]$'), '')
        .trim();
    if (RegExp(
      r'今天|昨天|明天|刚才|刚刚|今晚|这次|昨晚|这周|如果|可能|也许|大概|猜猜|好像|密码|验证码|私钥|api\s*key|(?:吗|呢|这样|这个|那个)$',
      caseSensitive: false,
    ).hasMatch(body)) {
      continue;
    }
    for (final (pattern, type, label) in _durableFacts) {
      if (pattern.hasMatch(body)) return (type: type, label: label, body: body);
    }
  }
  return null;
}
