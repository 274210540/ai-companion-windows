/// Frozen M2 (`v0.9.0` · Update 1) contract for local multi-account isolation,
/// legacy data migration, and `.aipartner.zip` encrypted backup/import.
///
/// Pure Dart with zero UI, SQLite, or Win32 dependencies so Codex (storage,
/// epoch-safe switching, crypto, Zip Slip protection) and Antigravity (account
/// micro-pill, migration confirmation, Dry Run import/export UI) run in full
/// parallel without blocking each other.
library;

/// Summary of one physically isolated local profile under `userdata/profiles/`.
class ProfileSummary {
  const ProfileSummary({
    required this.id,
    required this.displayName,
    required this.hasPin,
    required this.lastUsedAt,
    required this.isActive,
    this.avatarPath,
  });

  final String id;
  final String displayName;
  final bool hasPin;
  final DateTime lastUsedAt;
  final bool isActive;
  final String? avatarPath;
}

/// Read-only probe result from inspecting a legacy data directory.
/// Migration MUST NEVER run until the user explicitly confirms this preview.
class LegacyProbeResult {
  const LegacyProbeResult({
    required this.detected,
    this.legacyPath,
    this.schemaVersion,
    this.partnerCount = 0,
    this.sessionCount = 0,
    this.messageCount = 0,
    this.memoryCount = 0,
    this.providerCount = 0,
  });

  static const none = LegacyProbeResult(detected: false);

  final bool detected;
  final String? legacyPath;
  final int? schemaVersion;
  final int partnerCount;
  final int sessionCount;
  final int messageCount;
  final int memoryCount;
  final int providerCount;
}

/// Outcome of an atomic legacy migration (pre-backup -> temp verify -> switch).
class LegacyMigrationResult {
  const LegacyMigrationResult({
    required this.createdProfileId,
    required this.backupPath,
    required this.migratedPartners,
    required this.migratedMessages,
  });

  final String createdProfileId;
  final String backupPath;
  final int migratedPartners;
  final int migratedMessages;
}

/// Dry Run preview produced after verifying `checksums.json`, Zip Slip safety,
/// and `PRAGMA integrity_check` inside a temporary directory.
class BackupDryRunPreview {
  const BackupDryRunPreview({
    required this.archivePath,
    required this.formatVersion,
    required this.sourceAppVersion,
    required this.sourceSchemaVersion,
    required this.exportedAt,
    required this.includesEncryptedSecrets,
    required this.crossDeviceRequiresReauth,
    required this.partnerCount,
    required this.sessionCount,
    required this.messageCount,
    required this.memoryCount,
    this.conflictNotes = const [],
  });

  final String archivePath;
  final int formatVersion;
  final String sourceAppVersion;
  final int sourceSchemaVersion;
  final DateTime exportedAt;
  final bool includesEncryptedSecrets;

  /// When `true`, importing clears all local folder grants, device permissions,
  /// and task sources so the user must explicitly re-authorize on this PC.
  final bool crossDeviceRequiresReauth;
  final int partnerCount;
  final int sessionCount;
  final int messageCount;
  final int memoryCount;
  final List<String> conflictNotes;
}

/// Strategy when importing a `.aipartner.zip` archive.
/// UI MUST default to [asNewProfile] to avoid overwriting the active account.
enum BackupImportStrategy { asNewProfile, mergeOrReplaceExisting }

/// Export configuration. Plaintext API keys are strictly forbidden; keys are
/// omitted by default and may only be included when [includeEncryptedSecrets]
/// is `true` with a non-empty independent [passphrase].
class BackupExportRequest {
  const BackupExportRequest({
    required this.destinationPath,
    this.includeEncryptedSecrets = false,
    this.passphrase,
  });

  final String destinationPath;
  final bool includeEncryptedSecrets;
  final String? passphrase;
}

/// Local account management contract.
abstract interface class M2AccountsRepository {
  bool get isPortableMode;
  String get dataRootDisplayPath;

  /// Fixed GitHub Releases URL for manual download in M2's "关于" card
  /// (M2 performs zero background network version polling).
  String get manualReleasesUrl;

  List<ProfileSummary> listProfiles();
  ProfileSummary activeProfile();

  Future<ProfileSummary> createProfile({
    required String displayName,
    String? pin,
  });

  Future<void> switchProfile(String profileId, {String? pin});
  Future<void> lockActiveProfile();
  Future<void> renameProfile(String profileId, String newName);
  Future<void> deleteProfile(String profileId, {String? pin});
}

/// Legacy single-profile data importer contract.
abstract interface class M2LegacyImporterContract {
  Future<LegacyProbeResult> probeLegacyData();

  /// Must back up the legacy directory, verify integrity in a temp folder,
  /// and leave the original legacy folder untouched.
  Future<LegacyMigrationResult> migrateLegacyData({
    required String targetProfileName,
  });
}

/// `.aipartner.zip` backup export & Dry Run import contract.
abstract interface class M2BackupService {
  Future<String> exportArchive(BackupExportRequest request);
  Future<BackupDryRunPreview> previewArchive(String archivePath);
  Future<ProfileSummary> importArchive({
    required BackupDryRunPreview preview,
    required BackupImportStrategy strategy,
    required String targetProfileName,
    String? passphrase,
  });
}
