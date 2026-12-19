import 'package:companion/account_pill.dart';
import 'package:companion/contracts/m2_accounts_contract.dart';
import 'package:companion/settings_accounts.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeAccountsRepo implements M2AccountsRepository {
  @override
  final bool isPortableMode = true;

  @override
  final String dataRootDisplayPath = r'D:\Portable\AI-Companion\userdata';

  @override
  final String manualReleasesUrl =
      'https://github.com/example/ai-companion/releases';

  final List<ProfileSummary> _items = [
    ProfileSummary(
      id: 'p1',
      displayName: '星尘主账户',
      hasPin: false,
      lastUsedAt: DateTime(2026, 12, 18),
      isActive: true,
    ),
    ProfileSummary(
      id: 'p2',
      displayName: '私密空间',
      hasPin: true,
      lastUsedAt: DateTime(2026, 12, 17),
      isActive: false,
    ),
  ];

  String? lastSwitchedId;
  String? lastPinUsed;

  @override
  List<ProfileSummary> listProfiles() => List.unmodifiable(_items);

  @override
  ProfileSummary activeProfile() => _items.firstWhere((e) => e.isActive);

  @override
  Future<ProfileSummary> createProfile({
    required String displayName,
    String? pin,
  }) async {
    final created = ProfileSummary(
      id: 'p${_items.length + 1}',
      displayName: displayName,
      hasPin: pin != null && pin.isNotEmpty,
      lastUsedAt: DateTime(2026, 12, 18),
      isActive: false,
    );
    _items.add(created);
    return created;
  }

  @override
  Future<void> switchProfile(String profileId, {String? pin}) async {
    lastSwitchedId = profileId;
    lastPinUsed = pin;
    for (var i = 0; i < _items.length; i++) {
      final p = _items[i];
      _items[i] = ProfileSummary(
        id: p.id,
        displayName: p.displayName,
        hasPin: p.hasPin,
        lastUsedAt: p.lastUsedAt,
        isActive: p.id == profileId,
      );
    }
  }

  @override
  Future<void> lockActiveProfile() async {}

  @override
  Future<void> renameProfile(String profileId, String newName) async {}

  @override
  Future<void> deleteProfile(String profileId, {String? pin}) async {}
}

class _FakeLegacyImporter implements M2LegacyImporterContract {
  int migrateCalls = 0;

  @override
  Future<LegacyProbeResult> probeLegacyData() async => const LegacyProbeResult(
    detected: true,
    legacyPath: r'C:\Users\Demo\AppData\Roaming\companion',
    schemaVersion: 11,
    partnerCount: 3,
    sessionCount: 9,
    messageCount: 120,
    memoryCount: 18,
    providerCount: 2,
  );

  @override
  Future<LegacyMigrationResult> migrateLegacyData({
    required String targetProfileName,
  }) async {
    migrateCalls++;
    return const LegacyMigrationResult(
      createdProfileId: 'legacy-1',
      backupPath: r'D:\Portable\AI-Companion\userdata\backups\legacy.bak',
      migratedPartners: 3,
      migratedMessages: 120,
    );
  }
}

class _FakeBackupService implements M2BackupService {
  BackupExportRequest? lastExport;
  BackupImportStrategy? lastImportStrategy;
  String? lastImportPassphrase;

  @override
  Future<String> exportArchive(BackupExportRequest request) async {
    lastExport = request;
    return request.destinationPath;
  }

  @override
  Future<BackupDryRunPreview> previewArchive(String archivePath) async =>
      BackupDryRunPreview(
        archivePath: archivePath,
        formatVersion: 1,
        sourceAppVersion: '0.9.0',
        sourceSchemaVersion: 12,
        exportedAt: DateTime(2026, 12, 18),
        includesEncryptedSecrets: true,
        crossDeviceRequiresReauth: true,
        partnerCount: 2,
        sessionCount: 5,
        messageCount: 64,
        memoryCount: 11,
        conflictNotes: const ['存在同名伙伴「星遥」'],
      );

  @override
  Future<ProfileSummary> importArchive({
    required BackupDryRunPreview preview,
    required BackupImportStrategy strategy,
    required String targetProfileName,
    String? passphrase,
  }) async {
    lastImportStrategy = strategy;
    lastImportPassphrase = passphrase;
    return ProfileSummary(
      id: 'imp-1',
      displayName: targetProfileName,
      hasPin: false,
      lastUsedAt: DateTime(2026, 12, 18),
      isActive: false,
    );
  }
}

void main() {
  testWidgets(
    'ProfileAccountPill opens switcher and unlocks PIN-protected account cleanly',
    (tester) async {
      final repo = _FakeAccountsRepo();
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: SizedBox(
                  width: 240,
                  child: ProfileAccountPill(
                    profile: repo.activeProfile(),
                    isPortableMode: repo.isPortableMode,
                    onTap: () => showAccountSwitcherDialog(
                      context,
                      repository: repo,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('星尘主账户'), findsOneWidget);
      expect(find.text('便携模式 · 本地隔离'), findsOneWidget);

      await tester.tap(find.text('星尘主账户'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('私密空间'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '2468');
      await tester.tap(find.text('解锁'));
      await tester.pumpAndSettle();

      expect(repo.lastSwitchedId, 'p2');
      expect(repo.lastPinUsed, '2468');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AccountsBackupPanel enforces explicit legacy migration, zero-plaintext export, Dry Run reauth warning & fixed release link at 150%',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.reset);

      final repo = _FakeAccountsRepo();
      final legacy = _FakeLegacyImporter();
      final backup = _FakeBackupService();
      String? openedUrl;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AccountsBackupPanel(
                accounts: repo,
                legacyImporter: legacy,
                backupService: backup,
                pickExportPath: () async => r'D:\Backups\demo.aipartner.zip',
                pickImportPath: () async => r'D:\Backups\in.aipartner.zip',
                onOpenReleasesUrl: (u) => openedUrl = u,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Legacy data detected but NOT auto-migrated until user clicks confirm
      expect(legacy.migrateCalls, 0);
      expect(find.textContaining('探测到旧版本本地数据'), findsOneWidget);

      await tester.ensureVisible(find.text('确认无损迁移为新账户'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认无损迁移为新账户'));
      await tester.pumpAndSettle();
      expect(legacy.migrateCalls, 1);

      // 2. Default export excludes API keys (zero plaintext)
      await tester.ensureVisible(find.text('选择位置并导出备份'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择位置并导出备份'));
      await tester.pumpAndSettle();
      expect(backup.lastExport?.includeEncryptedSecrets, isFalse);
      expect(backup.lastExport?.passphrase, isNull);

      // 3. Dry Run import surfaces cross-device reauth warning & defaults to asNewProfile
      await tester.ensureVisible(find.text('选择备份包并预演差异'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择备份包并预演差异'));
      await tester.pumpAndSettle();
      expect(find.textContaining('检测到跨电脑备份'), findsOneWidget);

      final passField = find.widgetWithText(
        TextField,
        '输入导出时设置的备份口令以解密 API 密钥',
      );
      await tester.ensureVisible(passField);
      await tester.pumpAndSettle();
      await tester.enterText(passField, 'StrongPass!2026');

      await tester.ensureVisible(find.text('确认导入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认导入'));
      await tester.pumpAndSettle();
      expect(backup.lastImportStrategy, BackupImportStrategy.asNewProfile);
      expect(backup.lastImportPassphrase, 'StrongPass!2026');

      // 4. Fixed GitHub Releases link works manually with zero background polling
      await tester.ensureVisible(find.text('打开 GitHub Releases'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开 GitHub Releases'));
      await tester.pumpAndSettle();
      expect(openedUrl, repo.manualReleasesUrl);

      // 5. Enabling encrypted export disables export button until matching >=8-char passphrases are entered
      final encSwitch = find.byType(Switch);
      await tester.ensureVisible(encSwitch);
      await tester.pumpAndSettle();
      await tester.tap(encSwitch);
      await tester.pumpAndSettle();

      final exportBtnDisabled = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '选择位置并导出备份'),
      );
      expect(exportBtnDisabled.onPressed, isNull);

      final pass1 = find.widgetWithText(TextField, '设置独立备份口令（至少 8 位）');
      final pass2 = find.widgetWithText(TextField, '再次输入备份口令确认');
      await tester.ensureVisible(pass1);
      await tester.enterText(pass1, 'VaultKey#2026');
      await tester.ensureVisible(pass2);
      await tester.enterText(pass2, 'VaultKey#2026');
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('选择位置并导出备份'));
      await tester.tap(find.text('选择位置并导出备份'));
      await tester.pumpAndSettle();
      expect(backup.lastExport?.includeEncryptedSecrets, isTrue);
      expect(backup.lastExport?.passphrase, 'VaultKey#2026');
      expect(tester.takeException(), isNull);
    },
  );
}
