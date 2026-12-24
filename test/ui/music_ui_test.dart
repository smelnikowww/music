import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music/app/app_controller.dart';
import 'package:music/core/app/music_service.dart';
import 'package:music/core/archive/seven_zip.dart';
import 'package:music/core/archive/seven_zip_locator.dart';
import 'package:music/core/playback/playback_controller.dart';
import 'package:music/core/sync/git_client.dart';
import 'package:music/core/sync/git_models.dart';
import 'package:music/ui/file_actions.dart';
import 'package:music/ui/music_app.dart';
import 'package:music/ui/remote_commits_dialog.dart';

import '../helpers/fake_audio_player.dart';
import '../helpers/git_fixtures.dart';
import '../helpers/memory_vault.dart';

const _password = 'Ui-Test-Password-2026!';

class _FakeFileActions implements FileActions {
  @override
  Future<List<String>> pickAudioFiles() async => [];
  @override
  Future<PickedDirectory?> pickBackupDestination() async => null;
}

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
    tempDir = await Directory.systemTemp.createTemp('music_ui_');
    bareRepo = Directory('${tempDir.path}/remote.git')..createSync();
    await createBareRepo(bareRepo);
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Future<AppController> makeController(
    WidgetTester tester,
    Directory appData,
  ) async {
    late AppController controller;
    await tester.runAsync(() async {
      final exe = sevenZip;
      final service = await MusicService.open(
        appDataDir: appData,
        git: GitClient(),
        archiveBackend: exe == null ? null : SevenZipService(executable: exe),
        vault: MemoryVault(),
      );
      final playback = PlaybackController(
        player: FakeAudioPlayerAdapter(),
        extractTrack: (track, {protectedIds = const {}}) async =>
            File('${appData.path}/${track.id}.bin'),
      );
      controller = AppController(service: service, playback: playback);
    });
    return controller;
  }

  testWidgets('setup screen has no PIN field', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await makeController(
      tester,
      Directory('${tempDir.path}/setup-device'),
    );
    await tester.pumpWidget(
      MusicApp(controller: controller, fileActions: _FakeFileActions()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Первичная настройка'), findsOneWidget);
    expect(find.textContaining('PIN'), findsNothing);
    expect(find.text('Подключиться'), findsOneWidget);
  });

  testWidgets('remote commits dialog renders newest first and retries', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await makeController(
      tester,
      Directory('${tempDir.path}/commits-device'),
    );
    final commits = [
      GitCommit(
        sha: 'b' * 40,
        shortSha: 'bbbbbbb',
        author: 'Alice',
        date: DateTime.utc(2026, 12, 20, 12, 30, 45),
        subject: 'Newest commit',
      ),
      GitCommit(
        sha: 'a' * 40,
        shortSha: 'aaaaaaa',
        author: 'Bob',
        date: DateTime.utc(2026, 12, 19, 8, 5, 4),
        subject: 'Older commit',
      ),
    ];
    var fail = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteCommitsDialog(
          controller: controller,
          loader: () async {
            if (fail) {
              throw const GitException(GitErrorCode.network, 'network');
            }
            return commits;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Newest commit'), findsOneWidget);
    expect(find.text('Older commit'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Newest commit')).dy,
      lessThan(tester.getTopLeft(find.text('Older commit')).dy),
    );
    expect(find.textContaining('· Alice'), findsOneWidget);
    expect(find.textContaining(':45'), findsOneWidget);

    fail = true;
    await tester.tap(find.text('Обновить'));
    await tester.pumpAndSettle();
    expect(find.text('Нет связи с Git-репозиторием.'), findsOneWidget);
  });

  testWidgets('home screen shows library tree, controls and menu', (
    tester,
  ) async {
    if (sevenZip == null) {
      markTestSkipped('7z not installed');
      return;
    }
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await makeController(
      tester,
      Directory('${tempDir.path}/home-device'),
    );
    await tester.runAsync(() async {
      await controller.setup(
        repoUrl: bareRepo.path,
        branch: 'main',
        token: '',
        password: _password,
      );
      await controller.createFolder('Альбомы');
      final folderId = controller.service.library.tree.single.id;
      final audio = File('${tempDir.path}/track1.wav')
        ..writeAsBytesSync(List.generate(256, (i) => i % 251));
      await controller.importTracks([audio], parentFolderId: folderId);
    });
    await tester.pumpWidget(
      MusicApp(controller: controller, fileActions: _FakeFileActions()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Музыка'), findsOneWidget);
    expect(find.text('Играть всё'), findsNothing);
    expect(find.text('Перемешать'), findsNothing);
    expect(find.text('Альбомы'), findsOneWidget);
    await tester.tap(find.text('Альбомы'));
    await tester.pumpAndSettle();
    expect(find.text('track1'), findsOneWidget);

    await tester.runAsync(() async {
      await controller.playback.playAll(controller.service.library);
    });
    await tester.pumpAndSettle();
    expect(find.byTooltip('Закрыть плеер'), findsOneWidget);
    expect(find.byTooltip('Играть по порядку'), findsOneWidget);
    expect(find.byTooltip('Случайный порядок'), findsOneWidget);
    expect(find.byTooltip('Повторять трек'), findsOneWidget);
    final trackId = controller.service.library.tracks.keys.first;
    final trackTile = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(ValueKey('track-item:$trackId')),
        matching: find.byType(ListTile),
      ),
    );
    expect(trackTile.selected, isTrue);
    await tester.tap(find.byTooltip('Случайный порядок'));
    await tester.pumpAndSettle();
    expect(controller.playback.shuffleMode, isTrue);
    await tester.tap(find.byTooltip('Повторять трек'));
    await tester.pumpAndSettle();
    expect(controller.playback.repeatCurrent, isTrue);
    await tester.tap(find.byTooltip('Закрыть плеер'));
    await tester.pumpAndSettle();
    expect(controller.playback.hasTrack, isFalse);
    expect(find.byTooltip('Закрыть плеер'), findsNothing);

    await tester.tap(find.byTooltip('Меню'));
    await tester.pumpAndSettle();
    expect(find.text('Проверить облако'), findsOneWidget);
    expect(find.text('Компакт истории'), findsOneWidget);
    expect(find.text('Сохранить бэкап'), findsOneWidget);
  });
}
