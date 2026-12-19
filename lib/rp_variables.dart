import 'dart:convert';

import 'contracts/m3_workshop_contract.dart';

/// Declarative variable schema definition for M3-2B restricted state engine.
///
/// Zero JavaScript, zero `eval`, zero WebView HTML injection.
class RpVarDef {
  const RpVarDef({
    required this.name,
    required this.type,
    required this.defaultValue,
    this.label,
    this.min,
    this.max,
    this.showOnHud = true,
    this.hudKind = RpHudMetricKind.badge,
  });

  /// Variable key used in state maps and `<state_patch>` ops.
  final String name;

  /// `'int'`, `'double'`, `'bool'`, `'string'`, or `'list'`.
  final String type;
  final Object? defaultValue;
  final String? label;
  final num? min;
  final num? max;
  final bool showOnHud;
  final RpHudMetricKind hudKind;

  Map<String, Object?> toJson() => {
    'name': name,
    'type': type,
    'default': defaultValue,
    if (label != null) 'label': label,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    'show_on_hud': showOnHud,
    'hud_kind': hudKind.name,
  };

  factory RpVarDef.fromJson(Map<String, Object?> json) => RpVarDef(
    name: json['name'] as String,
    type: json['type'] as String? ?? 'string',
    defaultValue: json['default'],
    label: json['label'] as String?,
    min: json['min'] as num?,
    max: json['max'] as num?,
    showOnHud: json['show_on_hud'] != false,
    hudKind: RpHudMetricKind.values.firstWhere(
      (k) => k.name == json['hud_kind'],
      orElse: () => RpHudMetricKind.badge,
    ),
  );
}

typedef RpPatchResult = ({
  Map<String, Object?> nextState,
  Map<String, Object?> diff,
  List<String> rejected,
});

const _allowedVarOps = <String>{
  'set',
  'inc',
  'dec',
  'toggle',
  'list_add',
  'list_remove',
};

final _statePatchBlock = RegExp(
  r'<state_patch>\s*([\s\S]*?)\s*</state_patch>',
  caseSensitive: false,
);

/// Strips `<state_patch>...</state_patch>` blocks from visible assistant text.
String stripStatePatch(String raw) =>
    raw.replaceAll(_statePatchBlock, '').trimRight();

/// Extracts raw JSON payload inside `<state_patch>...</state_patch>` blocks.
List<String> extractStatePatchBlocks(String raw) => [
  for (final match in _statePatchBlock.allMatches(raw))
    if (match.group(1) != null) match.group(1)!.trim(),
];

/// Applies whitelisted declarative variable patches with strict key, type,
/// numeric clamp, and per-turn count checks. Invalid/malicious ops are dropped
/// and logged in `rejected`.
RpPatchResult applyStatePatch({
  required List<RpVarDef> schema,
  required Map<String, Object?> currentState,
  required String rawReply,
  int maxOpsPerTurn = 12,
}) {
  final defs = {for (final d in schema) d.name: d};
  final next = <String, Object?>{};
  for (final d in schema) {
    next[d.name] = currentState.containsKey(d.name)
        ? _cloneValue(currentState[d.name])
        : _cloneValue(d.defaultValue);
  }
  final diff = <String, Object?>{};
  final rejected = <String>[];

  final blocks = extractStatePatchBlocks(rawReply);
  if (blocks.isEmpty) {
    return (nextState: next, diff: diff, rejected: rejected);
  }

  var opsApplied = 0;
  for (final block in blocks) {
    if (block.contains('<script') || block.contains('javascript:')) {
      rejected.add('blocked_script_payload');
      continue;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(block);
    } catch (_) {
      rejected.add('invalid_json');
      continue;
    }
    if (decoded is! List) {
      rejected.add('patch_not_array');
      continue;
    }
    for (final item in decoded) {
      if (opsApplied >= maxOpsPerTurn) {
        rejected.add('max_ops_exceeded');
        break;
      }
      if (item is! Map) {
        rejected.add('op_not_object');
        continue;
      }
      final op = item['op']?.toString().trim() ?? '';
      final key = item['key']?.toString().trim() ?? '';
      final val = item['value'];
      if (!_allowedVarOps.contains(op)) {
        rejected.add('disallowed_op:$op');
        continue;
      }
      final def = defs[key];
      if (def == null) {
        rejected.add('unknown_key:$key');
        continue;
      }
      final before = _cloneValue(next[key]);
      final updated = _applySingleOp(def, op, before, val, rejected);
      if (updated != null) {
        opsApplied++;
        next[key] = updated.value;
        diff[key] = {'op': op, 'from': before, 'to': updated.value};
      }
    }
  }
  return (nextState: next, diff: diff, rejected: rejected);
}

({Object? value})? _applySingleOp(
  RpVarDef def,
  String op,
  Object? before,
  Object? rawValue,
  List<String> rejected,
) {
  switch (op) {
    case 'set':
      final coerced = _coerce(def, rawValue);
      if (coerced == null) {
        rejected.add('type_mismatch:${def.name}');
        return null;
      }
      return (value: coerced.value);
    case 'inc':
    case 'dec':
      if (def.type != 'int' && def.type != 'double') {
        rejected.add('numeric_op_on_${def.type}:${def.name}');
        return null;
      }
      if (rawValue is! num) {
        rejected.add('type_mismatch:${def.name}');
        return null;
      }
      final base = before is num ? before : 0;
      final delta = op == 'inc' ? rawValue : -rawValue;
      return (value: _clampNumeric(def, base + delta));
    case 'toggle':
      if (def.type != 'bool') {
        rejected.add('toggle_on_${def.type}:${def.name}');
        return null;
      }
      return (value: !(before == true));
    case 'list_add':
      if (def.type != 'list') {
        rejected.add('list_op_on_${def.type}:${def.name}');
        return null;
      }
      if (rawValue == null || '$rawValue'.trim().isEmpty) {
        rejected.add('invalid_list_item:${def.name}');
        return null;
      }
      final list = _asStringList(before);
      final item = '$rawValue'.trim();
      if (!list.contains(item)) list.add(item);
      return (value: list);
    case 'list_remove':
      if (def.type != 'list') {
        rejected.add('list_op_on_${def.type}:${def.name}');
        return null;
      }
      final list = _asStringList(before);
      list.remove('$rawValue'.trim());
      return (value: list);
    default:
      rejected.add('disallowed_op:$op');
      return null;
  }
}

({Object? value})? _coerce(RpVarDef def, Object? v) {
  switch (def.type) {
    case 'int':
      if (v is num) return (value: _clampNumeric(def, v.toInt()));
      return null;
    case 'double':
      if (v is num) return (value: _clampNumeric(def, v.toDouble()));
      return null;
    case 'bool':
      if (v is bool) return (value: v);
      return null;
    case 'string':
      if (v is String) {
        return (value: v.length > 500 ? v.substring(0, 500) : v);
      }
      return null;
    case 'list':
      if (v is List) return (value: _asStringList(v));
      return null;
    default:
      return null;
  }
}

num _clampNumeric(RpVarDef def, num v) {
  var result = v;
  if (def.min != null && result < def.min!) result = def.min!;
  if (def.max != null && result > def.max!) result = def.max!;
  return def.type == 'int' ? result.toInt() : result.toDouble();
}

List<String> _asStringList(Object? v) {
  if (v is List) {
    return [
      for (final item in v)
        if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
    ];
  }
  return <String>[];
}

Object? _cloneValue(Object? v) {
  if (v is List) return List<Object?>.from(v);
  if (v is Map) return Map<String, Object?>.from(v);
  return v;
}

/// Converts declarative variable schema + state into pure Flutter HUD metrics.
List<RpHudMetric> buildHudMetrics(
  List<RpVarDef> schema,
  Map<String, Object?> state,
) {
  final metrics = <RpHudMetric>[];
  for (final def in schema) {
    if (!def.showOnHud) continue;
    final val = state.containsKey(def.name) ? state[def.name] : def.defaultValue;
    final label = (def.label ?? def.name).trim();
    if (def.hudKind == RpHudMetricKind.bar &&
        (def.type == 'int' || def.type == 'double') &&
        def.min != null &&
        def.max != null &&
        def.max! > def.min!) {
      final numVal = val is num ? val : def.min!;
      final ratio = ((numVal - def.min!) / (def.max! - def.min!))
          .clamp(0.0, 1.0)
          .toDouble();
      metrics.add(
        RpHudMetric(
          key: def.name,
          label: label,
          displayValue: '$numVal / ${def.max}',
          kind: RpHudMetricKind.bar,
          ratio: ratio,
        ),
      );
    } else if (def.type == 'list') {
      final items = _asStringList(val);
      metrics.add(
        RpHudMetric(
          key: def.name,
          label: label,
          displayValue: items.isEmpty ? '无' : items.join(' · '),
          kind: RpHudMetricKind.item,
        ),
      );
    } else {
      final text = val is bool ? (val ? '是' : '否') : '${val ?? ""}';
      metrics.add(
        RpHudMetric(
          key: def.name,
          label: label,
          displayValue: text,
          kind: RpHudMetricKind.badge,
        ),
      );
    }
  }
  return metrics;
}
