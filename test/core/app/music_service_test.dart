import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/app/music_service.dart';
import 'package:music/core/archive/archive_errors.dart';
import 'package:music/core/archive/seven_zip.dart';
import 'package:music/core/archive/seven_zip_locator.dart';
import 'package:music/core/sync/git_client.dart';
import 'package:music/core/sync/git_models.dart';

import '../../helpers/git_fixtures.dart';
import '../../helpers/memory_vault.dart';

const _password = 'Music-Service-Password-2026!';

void main() {
  late Directory tempDir;
  late Directory bareRepo;
  late String remoteUrl;
  String? sevenZip;

  setUp(() async {
    try {
      sevenZip = SevenZipLocator(environment: Platform.environment).locate();
    } on ArchiveException {
      sevenZip = null;
    }
    tempDir = await Directory.systemTemp.createTemp('music_service_');
    bareRepo = Directory('${tempDir.path}/remote.git')..createSync();
    await createBareRepo(bareRepo);
    remoteUrl = bareRepo.path;
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Future<MusicService> openDevice(String name, {MemoryVault? vault}) async {
    final exe = sevenZip;
    return MusicService.open(
      appDataDir: Directory('${tempDir.path}/$name'),
      git: GitClient(),
      archiveBackend: exe == null ? null : SevenZipService(executable: exe),
      vault: vault ?? MemoryVault(),
    );
  }

  test(
    'initializes repo, imports tracks, syncs incrementally and backs up',
    () async {
      if (sevenZip == null) {
        markTestSkipped('7z is not installed');
        return;
      }
      final vaultA = MemoryVault();
      final a = await openDevice('a', vault: vaultA);
      final outcome = await a.initialize(
        repoUrl: remoteUrl,
        branch: 'main',
        token: '',
        archivePassword: _password,
      );
      expect(outcome.secretsPersisted, isTrue);
      expect(a.settings.initialized, isTrue);
      expect(a.settings.localDirty, isFalse);
      expect(vaultA.stored!.archivePassword, _password);

      final file1 = File('${tempDir.path}/one.wav')
        ..writeAsBytesSync(List.generate(1024, (i) => i % 127));
      final imported1 = await a.importTracks(
        [file1],
        onProgress: (done, total) {
          expect(done, 1);
          expect(total, 1);
        },
      );
      expect(imported1, hasLength(1));
      expect(a.library.tracks, hasLength(1));
      expect(
        File('${a.library.mediaDir.path}/${imported1.single.id}.7z')
            .existsSync(),
        isTrue,
      );
      expect(a.settings.localDirty, isTrue);
      await a.commitAndPush();

      // Second device gets the library from the existing repo.
      final b = await openDevice('b');
      await b.initialize(
        repoUrl: remoteUrl,
        branch: 'main',
        token: '',
        archivePassword: _password,
      );
      expect(b.library.tracks, hasLength(1));
      final firstId = imported1.single.id;
      expect(
        File('${b.library.mediaDir.path}/$firstId.7z').existsSync(),
        isTrue,
      );

      // A adds a second track; B pulls only the update.
      final file2 = File('${tempDir.path}/two.wav')
        ..writeAsBytesSync(List.generate(2048, (i) => i % 251));
      await a.importTracks([file2]);
      await a.commitAndPush();
      final client = GitClient();
      final trackedBefore = await client.remoteHead('main', repoDir: b.repoDir);
      final checkProgress = <GitProgress>[];
      final snapshot = await b.checkRemote(onProgress: checkProgress.add);
      expect(snapshot.relation, SyncRelation.remoteAhead);
      expect(snapshot.canPullCleanly, isTrue);
      expect(snapshot.remoteHead, isNot(trackedBefore));
      // Checking the cloud is lightweight: it must not fetch media blobs or
      // advance the remote-tracking ref.
      expect(
        await client.remoteHead('main', repoDir: b.repoDir),
        trackedBefore,
      );
      expect(
        checkProgress.any((p) => p.stage.contains('Получение данных')),
        isFalse,
      );
      await b.pullClean();
      expect(b.library.tracks, hasLength(2));
      expect(b.library.playOrder().map((t) => t.id), contains(firstId));

      // Fresh remote history is fetched, newest first.
      final historyProgress = <GitProgress>[];
      final history = await b.remoteCommits(onProgress: historyProgress.add);
      expect(history, isNotEmpty);
      expect(history.first.subject, 'Update music');
      expect(historyProgress, isNotEmpty);
      for (var i = 1; i < history.length; i++) {
        expect(history[i - 1].date.isBefore(history[i].date), isFalse);
      }

      // Local backup creates chosen/Музыка with config, README and media.
      final backupProgress = <String>[];
      final backupPath = await b.createBackup(
        destinationDirectory: Directory('${tempDir.path}/backups'),
        onProgress: (progress) => backupProgress.add(progress.stage),
      );
      expect(backupPath, endsWith('/backups/Музыка'));
      expect(File('$backupPath/config.json').existsSync(), isFalse);
      expect(File('$backupPath/config.7z').existsSync(), isTrue);
      expect(File('$backupPath/README.md').existsSync(), isTrue);
      for (final track in b.library.tracks.values) {
        expect(File('$backupPath/media/${track.id}.7z').existsSync(), isTrue);
      }
      expect(backupProgress.last, 'Бэкап готов');
    },
  );

  test('uncommitted local changes survive app restart via config.7z', () async {
    if (sevenZip == null) {
      markTestSkipped('7z is not installed');
      return;
    }
    final a = await openDevice('restart');
    await a.initialize(
      repoUrl: remoteUrl,
      branch: 'main',
      token: '',
      archivePassword: _password,
    );
    final file = File('${tempDir.path}/local.wav')
      ..writeAsBytesSync(List.generate(400, (i) => i % 231));
    final imported = await a.importTracks([file]);
    await a.renameTrack(imported.single.id, 'Локальное имя');
    await a.createFolder('Локальная папка');
    // No commit/push: restart must still see the edited state.
    final reopened = await openDevice('restart');
    await reopened.openSession(archivePassword: _password, gitToken: '');
    expect(reopened.library.track(imported.single.id)!.title, 'Локальное имя');
    expect(
      reopened.library.tree.any(
        (e) => e.isFolder && e.name == 'Локальная папка',
      ),
      isTrue,
    );
  });

  test('pull conflict detection and takeCloud restore remote state', () async {
    if (sevenZip == null) {
      markTestSkipped('7z is not installed');
      return;
    }
    final a = await openDevice('a');
    await a.initialize(
      repoUrl: remoteUrl,
      branch: 'main',
      token: '',
      archivePassword: _password,
    );
    final b = await openDevice('b');
    await b.initialize(
      repoUrl: remoteUrl,
      branch: 'main',
      token: '',
      archivePassword: _password,
    );
    final file = File('${tempDir.path}/track.wav')
      ..writeAsBytesSync(List.generate(512, (i) => i % 200));
    await a.importTracks([file]);
    await a.commitAndPush();
    await b.pullClean();
    // Both change config; divergence/conflict.
    await a.renameTrack(a.library.tracks.keys.first, 'From A');
    await a.commitAndPush();
    await b.renameTrack(b.library.tracks.keys.first, 'From B');
    final snapshot = await b.checkRemote();
    expect(snapshot.needsConflict, isTrue);
    await b.takeCloud();
    expect(b.library.tracks.values.first.title, 'From A');
    expect(b.settings.localDirty, isFalse);
  });
}
