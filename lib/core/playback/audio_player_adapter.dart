import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';

abstract interface class AudioPlayerAdapter {
  Stream<bool> get playingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;

  Future<void> open(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

class MediaKitAudioPlayerAdapter implements AudioPlayerAdapter {
  MediaKitAudioPlayerAdapter({Player? player}) : _player = player ?? Player();

  final Player _player;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<String> get errorStream => _player.stream.error;

  @override
  Future<void> open(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw FileSystemException('Аудиофайл не найден', path);
    }
    await _player.open(Media(path));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();
}
