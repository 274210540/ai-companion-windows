/// Frozen M3 (`v0.10.0` · Update 2A/2B) contract for the Role & Script Workshop,
/// deterministic Worldbook trace, redacted Request Inspector, and restricted
/// native Flutter HUD / variable checkpoint rollback.
///
/// Security invariants encoded at the contract level:
/// - Script sessions NEVER obtain host computer tool permissions (`allowTools`
///   is fixed `false`).
/// - Story turns never auto-write to reality memories; reality shared memory is
///   off by default (`allowSharedMemory = false`) unless explicitly opted in.
/// - Variable updates are declarative whitelist ops only (zero arbitrary JS or
///   WebView HTML execution).
library;

enum RpPinMode { pinned, followGlobal }

enum RpAssetKind { character, worldbook, preset, persona }

class RpAssetSummary {
  const RpAssetSummary({
    required this.id,
    required this.kind,
    required this.name,
    required this.subtitle,
    this.specTag,
    this.boundSessionCount = 0,
  });

  final int id;
  final RpAssetKind kind;
  final String name;
  final String subtitle;
  final String? specTag;
  final int boundSessionCount;
}

class SessionRpBindingSummary {
  const SessionRpBindingSummary({
    required this.sessionId,
    required this.characterName,
    required this.pinMode,
    this.worldbookName,
    this.presetName,
    this.personaName,
    this.allowSharedMemory = false,
  });

  final int sessionId;
  final String characterName;
  final RpPinMode pinMode;
  final String? worldbookName;
  final String? presetName;
  final String? personaName;
  final bool allowSharedMemory;

  /// Hard-locked invariant: imported roleplay assets NEVER gain computer tools.
  bool get allowTools => false;
}

class WorldbookTraceEntry {
  const WorldbookTraceEntry({
    required this.entryId,
    required this.title,
    required this.hit,
    required this.reason,
    required this.tokenCost,
  });

  final int entryId;
  final String title;
  final bool hit;

  /// `'constant'`, `'keyword_matched'`, `'budget_exceeded'`,
  /// `'keyword_not_matched'`, or `'disabled'`.
  final String reason;
  final int tokenCost;
}

class PromptSegmentCost {
  const PromptSegmentCost({
    required this.label,
    required this.tokens,
    required this.preview,
  });

  final String label;
  final int tokens;
  final String preview;
}

/// Redacted request snapshot for the Request Inspector. API keys and
/// Authorization headers MUST already be masked before crossing this boundary.
class RequestInspectSnapshot {
  const RequestInspectSnapshot({
    required this.totalEstimatedTokens,
    required this.tokenBudget,
    required this.segments,
    required this.worldbookTrace,
    this.degradedParams = const [],
  });

  final int totalEstimatedTokens;
  final int tokenBudget;
  final List<PromptSegmentCost> segments;
  final List<WorldbookTraceEntry> worldbookTrace;
  final List<String> degradedParams;
}

enum RpHudMetricKind { bar, badge, item }

/// Pure declarative data model for the native Flutter Starlight HUD (2B).
class RpHudMetric {
  const RpHudMetric({
    required this.key,
    required this.label,
    required this.displayValue,
    required this.kind,
    this.ratio,
  });

  final String key;
  final String label;
  final String displayValue;
  final RpHudMetricKind kind;

  /// `0.0..1.0` when [kind] is [RpHudMetricKind.bar].
  final double? ratio;
}

class RpCheckpointSummary {
  const RpCheckpointSummary({
    required this.snapshotId,
    required this.turnId,
    required this.diffSummary,
    required this.createdAt,
    this.label,
  });

  final int snapshotId;
  final int turnId;
  final String diffSummary;
  final DateTime createdAt;
  final String? label;
}

/// Workshop global asset repository contract (left floating island `工坊`).
abstract interface class M3WorkshopRepository {
  List<RpAssetSummary> listAssets(RpAssetKind kind);
  Future<RpAssetSummary> importCharacterCard(String filePath);
  Future<void> deleteAsset(RpAssetKind kind, int id);
  Future<int> startScriptSession({
    required int characterId,
    int? worldbookId,
    int? presetId,
    int? personaId,
  });
}

/// Per-session Stage controller contract (right drawer `舞台状态` tab).
abstract interface class M3StageController {
  SessionRpBindingSummary binding();
  List<RpHudMetric> hudMetrics();
  List<RpCheckpointSummary> checkpoints();
  RequestInspectSnapshot? latestInspect();

  Future<void> setPinMode(RpPinMode mode);
  Future<void> setAllowSharedMemory(bool allow);

  /// Rolls back ONLY variable state to [snapshotId]. MUST NEVER delete chat
  /// messages or reality long-term memories.
  Future<void> rollbackToCheckpoint(int snapshotId);
  Future<void> markCheckpoint(String label);
}
