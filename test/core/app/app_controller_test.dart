import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/app/app_controller.dart';
import 'package:music/core/app/music_service.dart';
import 'package:music/core/archive/seven_zip.dart';
import 'package:music/core/archive/seven_zip_locator.dart';
import 'package:music/core/playback/playback_controller.dart';
import 'package:music/core/sync/git_client.dart';

import '../../helpers/fake_audio_player.dart';
import '../../helpers/git_fixtures.dart';
import '../../helpers/memory_vault.dart';

const _password = 'Controller-Test-Password-2026!';

void main() {
  late Directory tempDir;
  late Directory bareRepo;
  String? sevenZip;

  setUp(() async {
    try {
      sevenZip = SevenZipLocator(environment: Platform.environment).locate();
    } catch (_) {
      sevenZip = null;
    }
    tempDir = await Directory.systemTemp.createTemp('music_controller_');
    bareRepo = Directory('${tempDir.path}/remote.git')..createSync();
    await createBareRepo(bareRepo);
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Future<AppController> makeController(
    String device,
    Directory appData,
    MemoryVault vault,
  ) async {
    final exe = sevenZip;
    final service = await MusicService.open(
      appDataDir: appData,
      git: GitClient(),
      archiveBackend: exe == null ? null : SevenZipService(executable: exe),
      vault: vault,
    );
    final adapter = FakeAudioPlayerAdapter();
    final playback = PlaybackController(
      player: adapter,
      extractTrack: (track, {protectedIds = const {}}) async =>
          File('${appData.path}/${track.id}.bin'),
    );
    return AppController(service: service, playback: playback);
  }

  test(
    'setup without PIN, auto-open from vault and fallback credentials',
    () async {
      if (sevenZip == null) {
        markTestSkipped('7z is not installed');
        return;
      }
      final appData = Directory('${tempDir.path}/device');
      final vault = MemoryVault();
      final controller = await makeController('a', appData, vault);
      await controller.bootstrap();
      expect(controller.phase, AppPhase.setup);

      final ok = await controller.setup(
        repoUrl: bareRepo.path,
        branch: 'main',
        token: '',
        password: _password,
      );
      expect(ok, isTrue);
      expect(controller.phase, AppPhase.ready);
      expect(controller.settings.initialized, isTrue);
      expect(vault.stored!.archivePassword, _password);
      await controller.playback.stop();

      // Reopen: secrets are read from OS vault automatically, no PIN screen.
      final reopened = await makeController('a', appData, vault);
      await reopened.bootstrap();
      expect(reopened.phase, AppPhase.ready);
      expect(reopened.fallbackRequired, isFalse);
      await reopened.playback.stop();

      // Without vault secrets: credentials screen (no PIN), then open session.
      final fallbackVault = MemoryVault();
      final fallbackController = await makeController(
        'a',
        appData,
        fallbackVault,
      );
      await fallbackController.bootstrap();
      expect(fallbackController.phase, AppPhase.credentials);
      expect(fallbackController.fallbackRequired, isTrue);
      final opened = await fallbackController.submitCredentials(
        password: _password,
        token: '',
      );
      expect(opened, isTrue);
      expect(fallbackController.phase, AppPhase.ready);
      await fallbackController.playback.stop();
    },
  );

  test('setup warns when keychain unavailable and wipes local data', () async {
    if (sevenZip == null) {
      markTestSkipped('7z is not installed');
      return;
    }
    final appData = Directory('${tempDir.path}/fallback');
    final vault = MemoryVault(available: false);
    final controller = await makeController('f', appData, vault);
    await controller.bootstrap();
    expect(controller.phase, AppPhase.setup);
    final ok = await controller.setup(
      repoUrl: bareRepo.path,
      branch: 'main',
      token: '',
      password: _password,
    );
    expect(ok, isTrue);
    expect(controller.settings.secretsPersisted, isFalse);
    expect(controller.setupWarning, isNotNull);
    expect(controller.phase, AppPhase.ready);

    final wiped = await controller.wipeAllData();
    expect(wiped, isTrue);
    expect(controller.phase, AppPhase.setup);
    expect(controller.settings.initialized, isFalse);
    await controller.playback.stop();
  });
}
