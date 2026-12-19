/// Frozen M1 (`v0.8.8`) contract between Codex (core/store/transactions) and
/// Antigravity (UI/dialogs/appearance widgets).
///
/// This file is pure Dart with zero UI or SQLite dependencies so both tracks
/// can develop and test in full isolation without blocking on each other.
library;

/// Explicit user decision for active/pending `contact_rules` linked to an
/// edited or deleted message (e.g. changing "周五提醒我" to "周六提醒我").
///
/// Callers MUST NOT default to [keep] when `linkedPlans` is non-empty; the user
/// must explicitly choose [keep] or [cancel] (or dismiss the dialog to abort).
enum PlanResolution { keep, cancel }

/// Distinguishes single-message deletion from paired latest-turn editing.
enum MessageImpactKind { deleteMessage, editTurn }

/// Lightweight summary of a `memories` / `memory_writes` row affected by a
/// message action.
class ImpactMemoryItem {
  const ImpactMemoryItem({
    required this.id,
    required this.label,
    required this.body,
    required this.action,
  });

  final int id;
  final String label;
  final String body;

  /// `'inserted'` or `'updated'` from `memory_writes.action`, or `'source'`
  /// when referenced directly via `memories.source_id`.
  final String action;
}

/// Lightweight summary of a `shared_memories` copy derived from this turn.
/// Shared copies are strictly read-only warnings and are NEVER cascade-deleted.
class ImpactSharedCopy {
  const ImpactSharedCopy({
    required this.sharedId,
    required this.label,
    required this.body,
  });

  final int sharedId;
  final String label;
  final String body;
}

/// Lightweight summary of an active/pending `contact_rules` plan linked to
/// this message or turn.
class ImpactPlanItem {
  const ImpactPlanItem({
    required this.ruleId,
    required this.kind,
    required this.body,
    required this.dueLabel,
  });

  final int ruleId;
  final String kind;
  final String body;
  final String dueLabel;
}

/// Optimistic concurrency baseline captured at preview time and re-verified
/// atomically inside the commit transaction.
class MessageImpactBaseline {
  const MessageImpactBaseline({
    required this.targetMessageId,
    required this.targetBodySignature,
    this.pairedAssistantId,
    this.pairedAssistantBodySignature,
    this.pairedAssistantSelectedVersion,
    this.linkedPlanIds = const [],
    this.dependenciesSignature,
  });

  final int targetMessageId;
  final String targetBodySignature;

  /// Non-null for [MessageImpactKind.editTurn] so both user & assistant rows
  /// are verified together.
  final int? pairedAssistantId;
  final String? pairedAssistantBodySignature;
  final int? pairedAssistantSelectedVersion;

  /// Sorted IDs of active/pending `contact_rules` observed at preview time.
  final List<int> linkedPlanIds;
  final String? dependenciesSignature;
}

/// Read-only impact preview for deleting a message or editing the latest
/// ordinary Q&A turn (checking BOTH user and assistant messages when editing).
class MessageImpact {
  const MessageImpact({
    required this.kind,
    required this.baseline,
    required this.quotedByHistoryCount,
    required this.referencedByDraft,
    required this.referencedByOutboxCount,
    this.turnMemories = const [],
    this.sharedCopies = const [],
    this.linkedPlans = const [],
  });

  final MessageImpactKind kind;
  final MessageImpactBaseline baseline;
  final int quotedByHistoryCount;
  final bool referencedByDraft;
  final int referencedByOutboxCount;
  final List<ImpactMemoryItem> turnMemories;
  final List<ImpactSharedCopy> sharedCopies;
  final List<ImpactPlanItem> linkedPlans;

  bool get hasQuoteImpact =>
      quotedByHistoryCount > 0 ||
      referencedByDraft ||
      referencedByOutboxCount > 0;

  bool get hasAnyImpact =>
      hasQuoteImpact ||
      turnMemories.isNotEmpty ||
      sharedCopies.isNotEmpty ||
      linkedPlans.isNotEmpty;
}

/// Thrown when the target message(s), selected reply version, or linked plans
/// changed between preview and commit. Callers abort and refresh the preview.
class StaleMessageImpactException implements Exception {
  const StaleMessageImpactException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Core backend contract for M1 paired-turn edit and single-message delete.
abstract interface class M1ChatOperations {
  /// Read-only preview before deleting a single non-streaming message.
  MessageImpact deleteImpact(int partnerId, int sessionId, int messageId);

  /// Read-only preview before editing the latest ordinary turn.
  /// MUST inspect quotes, drafts/outbox, memories, shared copies, and plans
  /// attached to BOTH the user message and its paired assistant reply.
  MessageImpact editTurnImpact(int partnerId, int sessionId, int userMessageId);

  /// Whether [userMessageId] is eligible for paired latest-turn editing.
  bool canEditTurn(int partnerId, int sessionId, int userMessageId);

  /// Atomically commits a paired turn edit after the new plain-text reply has
  /// finished streaming.
  ///
  /// Implementations MUST:
  /// - verify [expectedImpact.baseline] inside the transaction (throwing
  ///   [StaleMessageImpactException] on mismatch);
  /// - reject `linkedPlanAction == null` when `expectedImpact.linkedPlans` is
  ///   non-empty;
  /// - clear previous `message_revisions` for the assistant reply so old
  ///   answers can never mix with the edited question;
  /// - store [actualModelId] from the model that actually fulfilled this edit;
  /// - preserve user text in `drafts`/`outbox` while clearing stale quotes;
  /// - never cascade-delete `shared_memories`.
  void commitEditedTurn(
    int partnerId,
    int sessionId,
    int userMessageId, {
    required MessageImpact expectedImpact,
    required String newUserBody,
    required String newAssistantBody,
    required int? actualModelId,
    PlanResolution? linkedPlanAction,
  });

  /// Atomically deletes a single non-streaming message after verifying
  /// [expectedImpact.baseline], preserving draft/outbox body text while
  /// clearing stale quotes and never deleting shared memory copies.
  void deleteMessage(
    int partnerId,
    int sessionId,
    int messageId, {
    required MessageImpact expectedImpact,
    PlanResolution? linkedPlanAction,
  });
}

/// Immutable lightweight appearance preferences stored in `app_preferences`.
class AppearancePrefs {
  const AppearancePrefs({
    this.bubbleOpacityPercent = defaultBubbleOpacity,
    this.fontScalePercent = defaultFontScale,
    this.roleplayItalic = true,
    this.nativeCaptionTint = false,
  });

  static const int minBubbleOpacity = 60;
  static const int maxBubbleOpacity = 95;
  static const int defaultBubbleOpacity = 66;
  static const int defaultFontScale = 100;
  static const List<int> allowedFontScales = [90, 100, 110, 120];
  static const defaults = AppearancePrefs();

  final int bubbleOpacityPercent;
  final int fontScalePercent;
  final bool roleplayItalic;
  final bool nativeCaptionTint;

  AppearancePrefs copyWith({
    int? bubbleOpacityPercent,
    int? fontScalePercent,
    bool? roleplayItalic,
    bool? nativeCaptionTint,
  }) => AppearancePrefs(
    bubbleOpacityPercent: (bubbleOpacityPercent ?? this.bubbleOpacityPercent)
        .clamp(minBubbleOpacity, maxBubbleOpacity),
    fontScalePercent: allowedFontScales.contains(fontScalePercent)
        ? fontScalePercent!
        : this.fontScalePercent,
    roleplayItalic: roleplayItalic ?? this.roleplayItalic,
    nativeCaptionTint: nativeCaptionTint ?? this.nativeCaptionTint,
  );

  @override
  bool operator ==(Object other) =>
      other is AppearancePrefs &&
      other.bubbleOpacityPercent == bubbleOpacityPercent &&
      other.fontScalePercent == fontScalePercent &&
      other.roleplayItalic == roleplayItalic &&
      other.nativeCaptionTint == nativeCaptionTint;

  @override
  int get hashCode => Object.hash(
    bubbleOpacityPercent,
    fontScalePercent,
    roleplayItalic,
    nativeCaptionTint,
  );
}

/// Storage & capability contract for M1 lightweight appearance preferences.
abstract interface class M1AppearanceRepository {
  /// Whether the host OS/mode supports custom native titlebar tinting
  /// (e.g. Win11 >= 22000 and non-high-contrast). When `false`, the UI MUST
  /// NOT display an empty or disabled switch for it.
  bool get supportsNativeCaptionTint;

  AppearancePrefs loadAppearance();
  void saveAppearance(AppearancePrefs prefs);
  AppearancePrefs resetAppearance();
}
