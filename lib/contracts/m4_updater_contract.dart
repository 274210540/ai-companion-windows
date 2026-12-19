/// Frozen M4 (`v0.11.0 → v1.0.0` · Update 3) contract for Ed25519-signed
/// manifest checking, SHA-256 verified downloads, isolated `updater.exe`
/// handoff, and safe program vs database rollback guidance.
library;

enum UpdateChannel { stable, beta }

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  failed,
}

/// Verified update manifest metadata (Ed25519 signature MUST already be
/// verified against the embedded read-only public key before surfacing).
class VerifiedUpdateManifest {
  const VerifiedUpdateManifest({
    required this.channel,
    required this.version,
    required this.buildNumber,
    required this.publishedAt,
    required this.minAppVersion,
    required this.schemaVersion,
    required this.sizeBytes,
    required this.sha256,
    required this.notesMarkdown,
    required this.signatureVerified,
  });

  final UpdateChannel channel;
  final String version;
  final int buildNumber;
  final DateTime publishedAt;
  final String minAppVersion;
  final int schemaVersion;
  final int sizeBytes;
  final String sha256;
  final String notesMarkdown;
  final bool signatureVerified;
}

/// Shown when the user rolled back the app binary after a newer version had
/// already written new messages/memories to a higher-schema database.
///
/// The old binary MUST NEVER open the newer DB directly or silently overwrite
/// newer conversations.
class RollbackDbConflict {
  const RollbackDbConflict({
    required this.currentAppMaxSchema,
    required this.detectedDbSchema,
    required this.newerMessagesCount,
    required this.newerMemoriesCount,
    required this.preservedNewDbCopyPath,
    required this.preUpdateSnapshotPath,
  });

  final int currentAppMaxSchema;
  final int detectedDbSchema;
  final int newerMessagesCount;
  final int newerMemoriesCount;
  final String preservedNewDbCopyPath;
  final String preUpdateSnapshotPath;
}

class UpdateUiState {
  const UpdateUiState({
    required this.currentVersion,
    required this.channel,
    required this.phase,
    this.manifest,
    this.downloadProgress = 0,
    this.errorMessage,
    this.rollbackConflict,
  });

  final String currentVersion;
  final UpdateChannel channel;
  final UpdatePhase phase;
  final VerifiedUpdateManifest? manifest;
  final double downloadProgress;
  final String? errorMessage;
  final RollbackDbConflict? rollbackConflict;
}

abstract interface class M4UpdateService {
  UpdateUiState currentState();
  Future<UpdateUiState> setChannel(UpdateChannel channel);
  Future<UpdateUiState> checkForUpdates();
  Future<UpdateUiState> downloadAndVerify();
  Future<void> launchInstallerAndExit();
  Future<void> remindLater();

  /// Restores the pre-update DB snapshot ONLY after preserving a full copy of
  /// the newer database and getting explicit user confirmation.
  Future<void> restoreSnapshotPreservingNewCopy(RollbackDbConflict conflict);
}
