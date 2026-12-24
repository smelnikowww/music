import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_audio_player.dart';

import 'package:music/core/playback/playback_controller.dart';
import 'package:music/core/state/music_config.dart';
import 'package:music/core/state/music_library.dart';

TrackMeta _track(String id) => TrackMeta(
  id: id,
  name: '$id.mp3',
  ext: 'mp3',
  title: id,
  artist: '',
  archiveSize: 10,
  archiveSha256: 'a-$id',
  sourceSha256: 's-$id',
);

void main() {
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('music_playback_');
  });
  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Future<MusicLibrary> makeLibrary() async {
    final lib = await MusicLibrary.load(
      Directory('${tempDir.path}/repo'),
      createIfMissing: true,
    );
    await lib.createFolder('A');
    final folderA = lib.tree.single;
    await lib.createFolder('Sub', parentId: folderA.id);
    final sub = folderA.children.single;
    await lib.addTrack(_track('t1'), parentId: folderA.id);
    await lib.addTrack(_track('t2'), parentId: sub.id);
    await lib.addTrack(_track('t3'));
    await lib.addTrack(_track('t4'));
    return lib;
  }

  test(
    'playAll uses recursive top-down order and next/previous/completion',
    () async {
      final library = await makeLibrary();
      final adapter = FakeAudioPlayerAdapter();
      final extracted = <String>[];
      final controller = PlaybackController(
        player: adapter,
        extractTrack: (track, {protectedIds = const {}}) async {
          extracted.add(track.id);
          return File('${tempDir.path}/${track.id}.mp3');
        },
      );
      addTearDown(controller.dispose);
      await controller.playAll(library);
      expect(controller.queue.map((t) => t.id).toList(), [
        't2',
        't1',
        't3',
        't4',
      ]);
      expect(adapter.opened.single, endsWith('/t2.mp3'));
      expect(controller.loading, isFalse);
      // prefetch next
      await Future<void>.delayed(Duration.zero);
      expect(extracted, containsAll(['t2', 't1']));

      adapter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(adapter.opened.last, endsWith('/t1.mp3'));
      await controller.previous();
      expect(adapter.opened.last, endsWith('/t2.mp3'));
      await controller.seek(const Duration(seconds: 5));
      expect(adapter.seekCalls, 1);
      await controller.pause();
      expect(adapter.pauseCalls, greaterThan(0));
    },
  );

  test('shuffleAll plays all tracks once in shuffled mode', () async {
    final library = await makeLibrary();
    final adapter = FakeAudioPlayerAdapter();
    final controller = PlaybackController(
      player: adapter,
      extractTrack: (track, {protectedIds = const {}}) async =>
          File('${tempDir.path}/${track.id}.mp3'),
    );
    addTearDown(controller.dispose);
    await controller.shuffleAll(library);
    expect(controller.shuffleMode, isTrue);
    expect(controller.queue, hasLength(4));
    expect(controller.queue.map((t) => t.id).toSet(), {'t1', 't2', 't3', 't4'});
    expect(controller.queue.map((t) => t.id).length, 4);
  });

  test(
    'playFromTrack keeps full queue so previous goes to earlier tracks',
    () async {
      final library = await makeLibrary();
      final adapter = FakeAudioPlayerAdapter();
      final controller = PlaybackController(
        player: adapter,
        extractTrack: (track, {protectedIds = const {}}) async =>
            File('${tempDir.path}/${track.id}.mp3'),
      );
      addTearDown(controller.dispose);
      await controller.playFromTrack(library.track('t3')!, library);
      expect(controller.queue.map((t) => t.id).toList(), [
        't2',
        't1',
        't3',
        't4',
      ]);
      expect(controller.currentIndex, 2);
      expect(adapter.opened.single, endsWith('/t3.mp3'));
      await controller.previous();
      expect(adapter.opened.last, endsWith('/t1.mp3'));
      await controller.next();
      expect(adapter.opened.last, endsWith('/t3.mp3'));
    },
  );

  test('folders A(a), B(b): starting b then previous switches to a', () async {
    final library = await MusicLibrary.load(
      Directory('${tempDir.path}/two-folders'),
      createIfMissing: true,
    );
    await library.createFolder('А');
    final folderA = library.tree.single;
    await library.addTrack(_track('a'), parentId: folderA.id);
    await library.createFolder('Б');
    final folderB = library.tree[1];
    await library.addTrack(_track('b'), parentId: folderB.id);
    final adapter = FakeAudioPlayerAdapter();
    final controller = PlaybackController(
      player: adapter,
      extractTrack: (track, {protectedIds = const {}}) async =>
          File('${tempDir.path}/${track.id}.mp3'),
    );
    addTearDown(controller.dispose);

    await controller.playFromTrack(library.track('a')!, library);
    expect(adapter.opened.last, endsWith('/a.mp3'));
    await controller.next();
    expect(adapter.opened.last, endsWith('/b.mp3'));
    await controller.previous();
    expect(adapter.opened.last, endsWith('/a.mp3'));

    await controller.playFromTrack(library.track('b')!, library);
    expect(adapter.opened.last, endsWith('/b.mp3'));
    await controller.previous();
    expect(adapter.opened.last, endsWith('/a.mp3'));
  });

  test('extraction/open errors are reported without crashing', () async {
    final library = await makeLibrary();
    final adapter = FakeAudioPlayerAdapter()..openError = Exception('boom');
    final controller = PlaybackController(
      player: adapter,
      extractTrack: (track, {protectedIds = const {}}) async =>
          File('${tempDir.path}/${track.id}.mp3'),
    );
    addTearDown(controller.dispose);
    await controller.playAll(library);
    expect(controller.loading, isFalse);
    expect(controller.playing, isFalse);
    expect(controller.error, contains('Не удалось открыть трек'));
  });

  test(
    'mode buttons switch next-track selection sequentially and shuffled',
    () async {
      final library = await makeLibrary();
      final adapter = FakeAudioPlayerAdapter();
      final controller = PlaybackController(
        player: adapter,
        extractTrack: (track, {protectedIds = const {}}) async =>
            File('${tempDir.path}/${track.id}.mp3'),
      );
      addTearDown(controller.dispose);
      await controller.playFromTrack(library.track('t1')!, library);
      expect(controller.mode, PlaybackMode.sequential);
      expect(controller.currentTrack!.id, 't1');
      await controller.setMode(PlaybackMode.shuffle, library);
      expect(controller.mode, PlaybackMode.shuffle);
      expect(controller.currentTrack!.id, 't1');
      expect(controller.currentIndex, 0);
      expect(controller.queue.map((t) => t.id).toSet(), {
        't1',
        't2',
        't3',
        't4',
      });
      await controller.setMode(PlaybackMode.sequential, library);
      expect(controller.mode, PlaybackMode.sequential);
      expect(controller.currentTrack!.id, 't1');
      expect(controller.queue.map((t) => t.id).toList(), [
        't2',
        't1',
        't3',
        't4',
      ]);
      expect(controller.currentIndex, 1);
    },
  );

  test(
    'repeat current track replays it on completion and can be toggled',
    () async {
      final library = await makeLibrary();
      final adapter = FakeAudioPlayerAdapter();
      final controller = PlaybackController(
        player: adapter,
        extractTrack: (track, {protectedIds = const {}}) async =>
            File('${tempDir.path}/${track.id}.mp3'),
      );
      addTearDown(controller.dispose);
      await controller.playFromTrack(library.track('t1')!, library);
      controller.setRepeatCurrent(true);
      expect(controller.repeatCurrent, isTrue);
      final before = adapter.opened.length;
      adapter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.currentTrack!.id, 't1');
      expect(adapter.opened.length, before + 1);
      expect(adapter.opened.last, endsWith('/t1.mp3'));
      controller.setRepeatCurrent(false);
      adapter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.currentTrack!.id, 't3');
    },
  );
}
