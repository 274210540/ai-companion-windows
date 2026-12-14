// Some models echo internal DSML as message content instead of tool_calls.
// Treat it as display noise only. Never dispatch a tool from this text.
class ReplyText {
  static final _tag = RegExp(
    r'<\s*(/?)\s*[|｜][|｜\s]*dsml[|｜\s]+([\w.-]+)',
    caseSensitive: false,
  );
  static final _possible = RegExp(
    r'^<\s*/?\s*(?:[|｜][|｜\s]*(?:d(?:s(?:m(?:l.*)?)?)?)?)?$',
    caseSensitive: false,
    dotAll: true,
  );
  String _pending = '';
  String? _hiddenUntil;
  bool filtered = false;

  String add(String chunk) {
    final text = _pending + chunk;
    _pending = '';
    if (!text.contains('<')) return _hiddenUntil == null ? text : '';
    final out = StringBuffer();
    var start = 0;
    while (start < text.length) {
      final left = text.indexOf('<', start);
      if (_hiddenUntil == null) {
        out.write(text.substring(start, left < 0 ? text.length : left));
      }
      if (left < 0) break;
      final tag = _tag.matchAsPrefix(text, left);
      if (tag != null) {
        final right = text.indexOf('>', tag.end);
        if (right < 0) {
          _pending = text.substring(left);
          break;
        }
        filtered = true;
        final name = tag[2]!.toLowerCase();
        if (tag[1] == '/') {
          if (_hiddenUntil == name) _hiddenUntil = null;
        } else if (text[right - 1] != '/') {
          _hiddenUntil ??= name;
        }
        start = right + 1;
        continue;
      }
      // Only a possible partial delimiter needs to wait for the next SSE event.
      if (text.length - left <= 64 &&
          _possible.matchAsPrefix(text.substring(left)) != null) {
        _pending = text.substring(left);
        break;
      }
      if (_hiddenUntil == null) out.write('<');
      start = left + 1;
    }
    return out.toString();
  }

  String finish() {
    if (_hiddenUntil != null || _pending.contains(RegExp('[|｜]'))) {
      filtered = true;
      return '';
    }
    return _pending;
  }

  static String history(String value) {
    final filter = ReplyText();
    final text = filter.add(value) + filter.finish();
    if (!filter.filtered) return value;
    return text.trim().isEmpty ? '这次没有收到文字回复。' : text.trim();
  }
}
