import 'package:companion/contracts/m4_updater_contract.dart';
import 'package:companion/theme.dart';
import 'package:companion/update_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeUpdateService implements M4UpdateService {
  _FakeUpdateService({this.includeConflict = false});

  final bool includeConflict;
  UpdateChannel _channel = UpdateChannel.stable;
  bool remindedLater = false;
  bool installed = false;
  bool restoredSnapshot = false;

  @override
  UpdateUiState currentState() => UpdateUiState(
    currentVersion: '0.11.0',
    channel: _channel,
    phase: UpdatePhase.idle,
    rollbackConflict: includeConflict
        ? const RollbackDbConflict(
            currentAppMaxSchema: 14,
            detectedDbSchema: 15,
            newerMessagesCount: 6,
            newerMemoriesCount: 2,
            preservedNewDbCopyPath: r'D:\userdata\backups\new-copy.sqlite3',
            preUpdateSnapshotPath: r'D:\userdata\backups\pre-v14.sqlite3',
          )
        : null,
  );

  @override
  Future<UpdateUiState> setChannel(UpdateChannel channel) async {
    _channel = channel;
    return currentState();
  }

  @override
  Future<UpdateUiState> checkForUpdates() async => UpdateUiState(
    currentVersion: '0.11.0',
    channel: _channel,
    phase: UpdatePhase.available,
    manifest: VerifiedUpdateManifest(
      channel: _channel,
      version: '1.0.0',
      buildNumber: 100,
      publishedAt: DateTime(2027, 1, 15),
      minAppVersion: '0.11.0',
      schemaVersion: 14,
      sizeBytes: 48231904,
      sha256: 'a' * 64,
      notesMarkdown: '- 正式版 1.0 稳定交付',
      signatureVerified: true,
    ),
  );

  @override
  Future<UpdateUiState> downloadAndVerify() async => UpdateUiState(
    currentVersion: '0.11.0',
    channel: _channel,
    phase: UpdatePhase.readyToInstall,
    downloadProgress: 1.0,
    manifest: (await checkForUpdates()).manifest,
  );

  @override
  Future<void> launchInstallerAndExit() async => installed = true;

  @override
  Future<void> remindLater() async => remindedLater = true;

  @override
  Future<void> restoreSnapshotPreservingNewCopy(
    RollbackDbConflict conflict,
  ) async => restoredSnapshot = true;
}

void main() {
  testWidgets(
    'UpdateCenterPanel verifies signature flow, allows remind-later without force close, and guards newer DB on rollback at 150%',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.reset);

      final svc = _FakeUpdateService(includeConflict: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UpdateCenterPanel(service: svc),
            ),
          ),
        ),
      );

      // 1. Rollback DB conflict clearly surfaces delta & requires explicit user action
      expect(find.textContaining('多出的 6 条对话与 2 条记忆'), findsOneWidget);
      await tester.tap(find.text('另存新库副本并恢复快照'));
      await tester.pumpAndSettle();
      expect(svc.restoredSnapshot, isTrue);

      // 2. Check updates -> Ed25519 badge -> remind later works -> download & install
      await tester.ensureVisible(find.text('检查更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ed25519 验签通过'), findsOneWidget);

      await tester.ensureVisible(find.text('稍后提醒'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('稍后提醒'));
      await tester.pumpAndSettle();
      expect(svc.remindedLater, isTrue);

      await tester.ensureVisible(find.text('下载并校验安装包'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载并校验安装包'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('立即重启并安全安装'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即重启并安全安装'));
      await tester.pumpAndSettle();
      expect(svc.installed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UpdateCenterPanel disables download/install whenever Ed25519 signature verification is false',
    (tester) async {
      final svc = _UnsignedUpdateService();
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UpdateCenterPanel(service: svc),
            ),
          ),
        ),
      );

      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();

      expect(find.textContaining('签名未通过（已阻止）'), findsOneWidget);
      final dlBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '下载并校验安装包'),
      );
      expect(dlBtn.onPressed, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}

class _UnsignedUpdateService extends _FakeUpdateService {
  @override
  Future<UpdateUiState> checkForUpdates() async => UpdateUiState(
    currentVersion: '0.11.0',
    channel: UpdateChannel.stable,
    phase: UpdatePhase.available,
    manifest: VerifiedUpdateManifest(
      channel: UpdateChannel.stable,
      version: '1.0.0',
      buildNumber: 100,
      publishedAt: DateTime(2027, 1, 15),
      minAppVersion: '0.11.0',
      schemaVersion: 14,
      sizeBytes: 1024,
      sha256: 'b' * 64,
      notesMarkdown: '- 伪造包测试',
      signatureVerified: false,
    ),
  );
}
