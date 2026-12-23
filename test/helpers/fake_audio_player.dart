import 'dart:async';

import 'package:music/core/playback/audio_player_adapter.dart';

class FakeAudioPlayerAdapter implements AudioPlayerAdapter {
  final _playing = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _error = StreamController<String>.broadcast();
  final List<String> opened = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int seekCalls = 0;
  Object? openError;

  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<Duration> get positionStream => _position.stream;
  @override
  Stream<Duration> get durationStream => _duration.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<String> get errorStream => _error.stream;

  @override
  Future<void> open(String path) async {
    if (openError != null) throw openError!;
    opened.add(path);
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls++;
    _position.add(position);
  }

  void complete() => _completed.add(true);

  @override
  Future<void> dispose() async {
    await _playing.close();
    await _position.close();
    await _duration.close();
    await _completed.close();
    await _error.close();
  }
}
