import 'dart:convert';

import 'contracts/m3_workshop_contract.dart';

class WorldbookEntryRecord {
  const WorldbookEntryRecord({
    required this.id,
    required this.title,
    required this.keys,
    required this.secondaryKeys,
    required this.content,
    this.constant = false,
    this.enabled = true,
    this.priority = 100,
    this.insertionOrder = 100,
    this.position = 'before_char',
    this.depth = 4,
  });

  final int id;
  final String title;
  final List<String> keys;
  final List<String> secondaryKeys;
  final String content;
  final bool constant;
  final bool enabled;
  final int priority;
  final int insertionOrder;
  final String position;
  final int depth;

  int get tokenCost => utf8.encode(content).length + 12;
}

typedef WorldbookEvaluation = ({
  List<WorldbookEntryRecord> selected,
  List<WorldbookTraceEntry> trace,
  int usedTokens,
});

/// Deterministic Worldbook trigger engine.
///
/// Order:
/// 1. Disabled entries -> trace `'disabled'`
/// 2. Constant entries -> candidate (`'constant'`)
/// 3. Keyword entries -> case-insensitive primary OR + optional secondary AND
/// 4. Sort candidates by `constant DESC, priority DESC, insertionOrder ASC, id ASC`
/// 5. Accumulate token cost within [tokenBudget]; overflow -> `'budget_exceeded'`
WorldbookEvaluation evaluateWorldbook({
  required List<WorldbookEntryRecord> entries,
  required String currentInput,
  required List<String> recentMessages,
  int scanDepth = 6,
  int tokenBudget = 1500,
}) {
  final tail = recentMessages.length <= scanDepth
      ? recentMessages
      : recentMessages.sublist(recentMessages.length - scanDepth);
  final haystack = [...tail, currentInput].join('\n').toLowerCase();

  final candidates = <(WorldbookEntryRecord entry, String reason)>[];
  final traceMap = <int, WorldbookTraceEntry>{};

  for (final entry in entries) {
    final cost = entry.tokenCost;
    if (!entry.enabled) {
      traceMap[entry.id] = WorldbookTraceEntry(
        entryId: entry.id,
        title: entry.title,
        hit: false,
        reason: 'disabled',
        tokenCost: cost,
      );
      continue;
    }
    if (entry.constant) {
      candidates.add((entry, 'constant'));
      continue;
    }
    final primaryMatched = entry.keys.any(
      (k) => k.trim().isNotEmpty && haystack.contains(k.trim().toLowerCase()),
    );
    final secondaryMatched =
        entry.secondaryKeys.isEmpty ||
        entry.secondaryKeys.any(
          (k) =>
              k.trim().isNotEmpty && haystack.contains(k.trim().toLowerCase()),
        );
    if (primaryMatched && secondaryMatched) {
      candidates.add((entry, 'keyword_matched'));
    } else {
      traceMap[entry.id] = WorldbookTraceEntry(
        entryId: entry.id,
        title: entry.title,
        hit: false,
        reason: 'keyword_not_matched',
        tokenCost: cost,
      );
    }
  }

  candidates.sort((a, b) {
    if (a.$1.constant != b.$1.constant) return a.$1.constant ? -1 : 1;
    final pri = b.$1.priority.compareTo(a.$1.priority);
    if (pri != 0) return pri;
    final order = a.$1.insertionOrder.compareTo(b.$1.insertionOrder);
    if (order != 0) return order;
    return a.$1.id.compareTo(b.$1.id);
  });

  final selected = <WorldbookEntryRecord>[];
  var usedTokens = 0;
  for (final pair in candidates) {
    final entry = pair.$1;
    final cost = entry.tokenCost;
    if (usedTokens + cost <= tokenBudget) {
      usedTokens += cost;
      selected.add(entry);
      traceMap[entry.id] = WorldbookTraceEntry(
        entryId: entry.id,
        title: entry.title,
        hit: true,
        reason: pair.$2,
        tokenCost: cost,
      );
    } else {
      traceMap[entry.id] = WorldbookTraceEntry(
        entryId: entry.id,
        title: entry.title,
        hit: false,
        reason: 'budget_exceeded',
        tokenCost: cost,
      );
    }
  }

  final trace = [
    for (final entry in entries)
      if (traceMap.containsKey(entry.id)) traceMap[entry.id]!,
  ];
  return (selected: selected, trace: trace, usedTokens: usedTokens);
}
