import 'rp_variables.dart';

// Some models echo internal DSML as message content instead of tool_calls, and
// RP turns append declarative `<state_patch>...</state_patch>` blocks.
// Treat both as hidden metadata during streaming, history, search, and quotes.
class ReplyText {
  ReplyText({this.stripStatePatches = true});
  final bool stripStatePatches;

  static final _tag = RegExp(
    r'<\s*(/?)\s*[|｜][|｜\s]*dsml[|｜\s]+([\w.-]+)',
    caseSensitive: false,
  );
  static final _statePatchTag = RegExp(
    r'<\s*(/?)\s*state_patch\b',
    caseSensitive: false,
  );
  static final _possible = RegExp(
    r'^<\s*/?\s*(?:[|｜][|｜\s]*(?:d(?:s(?:m(?:l.*)?)?)?)?|s(?:t(?:a(?:t(?:e(?:_(?:p(?:a(?:t(?:c(?:h.*)?)?)?)?)?)?)?)?)?)?)?$',
    caseSensitive: false,
    dotAll: true,
  );
  static final _possibleDsml = RegExp(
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
      final dsmlTag = _tag.matchAsPrefix(text, left);
      final patchTag = dsmlTag == null && stripStatePatches
          ? _statePatchTag.matchAsPrefix(text, left)
          : null;
      if (dsmlTag != null || patchTag != null) {
        final endPos = dsmlTag?.end ?? patchTag!.end;
        final right = text.indexOf('>', endPos);
        if (right < 0) {
          _pending = text.substring(left);
          break;
        }
        filtered = true;
        final isClosing = (dsmlTag?[1] ?? patchTag![1]) == '/';
        final name = dsmlTag != null
            ? dsmlTag[2]!.toLowerCase()
            : 'state_patch';
        if (isClosing) {
          if (_hiddenUntil == name) _hiddenUntil = null;
        } else if (text[right - 1] != '/') {
          _hiddenUntil ??= name;
        }
        start = right + 1;
        continue;
      }
      // Only a possible partial delimiter needs to wait for the next SSE event.
      final partial = stripStatePatches ? _possible : _possibleDsml;
      if (text.length - left <= 64 &&
          partial.matchAsPrefix(text.substring(left)) != null) {
        _pending = text.substring(left);
        break;
      }
      if (_hiddenUntil == null) out.write('<');
      start = left + 1;
    }
    return out.toString();
  }

  String finish() {
    if (_hiddenUntil != null ||
        _pending.contains(RegExp('[|｜]')) ||
        (stripStatePatches && _pending.toLowerCase().contains('state_patch'))) {
      filtered = true;
      return '';
    }
    return _pending;
  }

  static String history(String value) {
    final filter = ReplyText();
    var text = filter.add(value) + filter.finish();
    final stripped = stripStatePatch(text);
    final patchRemoved = stripped != text;
    if (!filter.filtered && !patchRemoved) return value;
    text = stripped;
    return text.trim().isEmpty ? '这次没有收到文字回复。' : text.trim();
  }
}
