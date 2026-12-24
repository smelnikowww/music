import 'dart:async';

import 'package:audio_service/audio_service.dart';

import 'playback_controller.dart';

/// Android media session / foreground notification bridge.
class MusicAudioHandler extends BaseAudioHandler {
  MusicAudioHandler(this.controller) {
    controller.addListener(_onControllerChanged);
    _sync(force: true);
  }

  final PlaybackController controller;
  String _lastStateKey = '';
  DateTime _lastSync = DateTime.fromMillisecondsSinceEpoch(0);
  List<String> _lastQueueIds = const [];

  void _onControllerChanged() {
    final now = DateTime.now();
    final track = controller.currentTrack;
    final key =
        '${track?.id}|${controller.playing}|${controller.loading}|${controller.error}|${controller.queue.length}|${controller.mode.name}|${controller.repeatCurrent}';
    if (key != _lastStateKey ||
        now.difference(_lastSync) >= const Duration(milliseconds: 800)) {
      _sync(force: false);
    }
  }

  void _sync({required bool force}) {
    _lastSync = DateTime.now();
    final track = controller.currentTrack;
    _lastStateKey =
        '${track?.id}|${controller.playing}|${controller.loading}|${controller.error}|${controller.queue.length}|${controller.mode.name}|${controller.repeatCurrent}';
    final queueIds = controller.queue.map((t) => t.id).toList();
    if (force || queueIds.join('|') != _lastQueueIds.join('|')) {
      _lastQueueIds = queueIds;
      queue.add([
        for (final item in controller.queue)
          MediaItem(
            id: item.id,
            title: item.title,
            artist: item.artist.isEmpty ? item.name : item.artist,
            duration: item.durationMs != null
                ? Duration(milliseconds: item.durationMs!)
                : null,
          ),
      ]);
    }
    mediaItem.add(
      track == null
          ? null
          : MediaItem(
              id: track.id,
              title: track.title,
              artist: track.artist.isEmpty ? track.name : track.artist,
              duration: controller.duration > Duration.zero
                  ? controller.duration
                  : (track.durationMs != null
                        ? Duration(milliseconds: track.durationMs!)
                        : null),
            ),
    );
    final AudioProcessingState processing;
    if (controller.loading) {
      processing = AudioProcessingState.buffering;
    } else if (controller.error != null) {
      processing = AudioProcessingState.error;
    } else if (track == null) {
      processing = AudioProcessingState.idle;
    } else {
      processing = AudioProcessingState.ready;
    }
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (controller.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 3],
        processingState: processing,
        playing: controller.playing,
        updatePosition: controller.position,
        bufferedPosition: controller.position,
        speed: 1.0,
        queueIndex: controller.currentIndex >= 0
            ? controller.currentIndex
            : null,
        shuffleMode: controller.shuffleMode
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        repeatMode: controller.repeatCurrent
            ? AudioServiceRepeatMode.one
            : AudioServiceRepeatMode.none,
        errorMessage: controller.error,
      ),
    );
  }

  @override
  Future<void> play() => controller.resume();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seek(Duration position) => controller.seek(position);

  @override
  Future<void> skipToNext() => controller.next();

  @override
  Future<void> skipToPrevious() => controller.previous();

  @override
  Future<void> stop() async {
    await controller.stop();
    await super.stop();
  }

  void disposeHandler() {
    controller.removeListener(_onControllerChanged);
  }
}
