import 'dart:io';

import 'package:companion/data_root.dart';
import 'package:companion/profiles.dart';
import 'package:companion/store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late ProfileManager manager;
  var clock = DateTime(2030);
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('profiles-test-');
    manager = ProfileManager(DataRoot(temp), clock: () => clock);
    await manager.initialize();
  });
  tearDown(() {
    manager.dispose();
    temp.deleteSync(recursive: true);
  });
  test(
    'twenty switches isolate identical ids, draft, memory and API keys',
    () async {
      final a = manager.activeProfile(),
          b = await manager.createProfile(displayName: '另一个');
      for (final p in [a, b]) {
        await manager.switchProfile(p.id);
        final db = manager.store!;
        final id = db.savePartner(null, {
          'name': p.displayName,
          'description': '朋友',
        });
        final s = db.newSession(id);
        db.finish(id, db.beginTurn(id, s, p.displayName), '回答', 'complete');
        db.saveDraft(s, p.displayName);
        db.saveMemory(id, null, '基本信息', '名字', p.displayName);
        await manager.credentials.write(
          key: db.dataRoot.secretKey('same'),
          value: p.displayName,
        );
      }
      for (var i = 0; i < 20; i++) {
        final p = i.isEven ? a : b;
        final old = manager.epoch;
        await manager.switchProfile(p.id);
        final db = manager.store!;
        expect(manager.epoch, greaterThan(old));
        expect(db.partners().single['name'], p.displayName);
        expect(db.messages(1, 1).first['body'], p.displayName);
        expect(db.draft(1), p.displayName);
        expect(db.memories(1).single['body'], p.displayName);
        expect(
          await manager.credentials.read(key: db.dataRoot.secretKey('same')),
          p.displayName,
        );
      }
      await manager.renameProfile(a.id, '新名字');
      await manager.deleteProfile(a.id);
      expect(manager.listProfiles(), hasLength(1));
      await expectLater(manager.deleteProfile(b.id), throwsStateError);
    },
  );
  test(
    'default account can lock and change PIN only with the existing PIN',
    () async {
      final id = manager.activeProfile().id;
      await manager.setActivePin('1234');
      expect(manager.activeProfile().hasPin, isTrue);
      await expectLater(
        manager.setActivePin('4567', previous: '0000'),
        throwsStateError,
      );
      await manager.setActivePin('4567', previous: '1234');
      await manager.lockActiveProfile();
      await manager.switchProfile(id, pin: '4567');
      expect(manager.store, isNotNull);
      await expectLater(
        manager.setActivePin('', previous: '0000'),
        throwsStateError,
      );
      await manager.setActivePin('', previous: '4567');
      expect(manager.activeProfile().hasPin, isFalse);
    },
  );
  test('PIN lock, persisted backoff and cold start guard', () async {
    final p = await manager.createProfile(displayName: '私密', pin: '3815');
    await manager.switchProfile(p.id, pin: '3815');
    await manager.lockActiveProfile();
    expect(manager.store, isNull);
    for (int i = 0; i < 5; i++) {
      await expectLater(
        manager.switchProfile(p.id, pin: '0000'),
        throwsStateError,
      );
    }
    manager.dispose();
    manager = ProfileManager(DataRoot(temp), clock: () => clock);
    await manager.initialize();
    expect(manager.store, isNull);
    await expectLater(
      manager.switchProfile(p.id, pin: '3815'),
      throwsStateError,
    );
    clock = clock.add(const Duration(seconds: 31));
    await manager.switchProfile(p.id, pin: '3815');
    expect(manager.store, isNotNull);
  });
  test(
    'portable roots use the flagged directory, not the installed location',
    () {
      final app = Directory('${temp.path}/app')..createSync();
      final exe = File('${app.path}/companion.exe');
      expect(DataRoot.portableDirectory(exe), isNull);
      File('${temp.path}/portable.flag').createSync();
      expect(DataRoot.portableDirectory(exe)!.parent.path, temp.path);
    },
  );
}
