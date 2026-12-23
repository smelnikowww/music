import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/playback/music_audio_handler.dart';
import 'package:music/core/playback/playback_controller.dart';
import 'package:music/core/state/music_config.dart';
import 'package:music/core/state/music_library.dart';

import '../../helpers/fake_audio_player.dart';

void main() {
  test('audio handler mirrors playback state and media controls', () async {
    final temp = await Directory.systemTemp.createTemp('music_handler_');
    addTearDown(() => temp.delete(recursive: true));
    final library = await MusicLibrary.load(
      Directory('${temp.path}/repo'),
      createIfMissing: true,
    );
    await library.addTrack(
      const TrackMeta(
        id: 't1',
        name: 'song.mp3',
        ext: 'mp3',
        title: 'Песня',
        artist: 'Исполнитель',
        archiveSize: 10,
        archiveSha256: 'a',
        sourceSha256: 's',
      ),
    );
    final adapter = FakeAudioPlayerAdapter();
    final controller = PlaybackController(
      player: adapter,
      extractTrack: (track, {protectedIds = const {}}) async =>
          File('${temp.path}/${track.id}.mp3'),
    );
    final handler = MusicAudioHandler(controller);
    addTearDown(() async {
      handler.disposeHandler();
      controller.dispose();
    });
    await controller.playAll(library);
    await Future<void>.delayed(Duration.zero);
    expect(handler.mediaItem.value?.title, 'Песня');
    expect(handler.mediaItem.value?.artist, 'Исполнитель');
    expect(handler.playbackState.value.playing, isTrue);
    expect(handler.queue.value.single.id, 't1');
    await handler.pause();
    expect(controller.playing, isFalse);
    await handler.seek(const Duration(seconds: 3));
    expect(adapter.seekCalls, 1);
    await handler.stop();
    expect(controller.hasTrack, isFalse);
    expect(handler.mediaItem.value, isNull);
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
  });
}
