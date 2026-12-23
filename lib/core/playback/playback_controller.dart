import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../state/music_config.dart';
import '../state/music_library.dart';
import 'audio_player_adapter.dart';

typedef ExtractTrackCallback = Future<File> Function(
  TrackMeta track, {
  Set<String> protectedIds,
});

class PlaybackController extends ChangeNotifier {
  PlaybackController({required this.player, required this.extractTrack}) {
    _subscriptions.add(
      player.playingStream.listen((value) {
        if (_playing != value) {
          _playing = value;
          notifyListeners();
        }
      }),
    );
    _subscriptions.add(
      player.positionStream.listen((value) {
        _position = value;
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.durationStream.listen((value) {
        _duration = value;
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.completedStream.listen((completed) {
        if (completed && hasTrack && !_loading && !_handlingCompleted) {
          _handlingCompleted = true;
          unawaited(next().whenComplete(() => _handlingCompleted = false));
        }
      }),
    );
    _subscriptions.add(
      player.errorStream.listen((message) {
        _error = message;
        notifyListeners();
      }),
    );
  }

  final AudioPlayerAdapter player;
  final ExtractTrackCallback extractTrack;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  List<TrackMeta> _queue = const [];
  int _index = -1;
  bool _shuffleMode = false;
  bool _playing = false;
  bool _loading = false;
  final bool _buffering = false;
  bool _handlingCompleted = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  int _generation = 0;

  List<TrackMeta> get queue => List.unmodifiable(_queue);
  int get currentIndex => _index;
  bool get shuffleMode => _shuffleMode;
  bool get playing => _playing;
  bool get loading => _loading;
  bool get buffering => _buffering;
  String? get error => _error;
  Duration get position => _position;
  Duration get duration => _duration;
  TrackMeta? get currentTrack =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;
  bool get hasTrack => currentTrack != null;

  Future<void> playAll(MusicLibrary library) async {
    final order = library.playOrder();
    if (order.isEmpty) return;
    await _startQueue(order, shuffleMode: false);
  }

  Future<void> shuffleAll(MusicLibrary library) async {
    final order = library.playOrder();
    if (order.isEmpty) return;
    final shuffled = List<TrackMeta>.from(order);
    if (shuffled.length > 1) {
      final random = Random();
      for (var i = shuffled.length - 1; i > 0; i--) {
        final j = random.nextInt(i + 1);
        final tmp = shuffled[i];
        shuffled[i] = shuffled[j];
        shuffled[j] = tmp;
      }
      if (shuffled.first.id == order.first.id) {
        final tmp = shuffled[0];
        shuffled[0] = shuffled[shuffled.length - 1];
        shuffled[shuffled.length - 1] = tmp;
      }
    }
    await _startQueue(shuffled, shuffleMode: true);
  }

  Future<void> playFromTrack(TrackMeta track, MusicLibrary library) async {
    final order = library.playOrder();
    final index = order.indexWhere((item) => item.id == track.id);
    if (index == -1) {
      await _startQueue([track], shuffleMode: false);
    } else {
      await _startQueue(order, shuffleMode: false, startIndex: index);
    }
  }

  Future<void> _startQueue(
    List<TrackMeta> queue, {
    required bool shuffleMode,
    int startIndex = 0,
  }) async {
    _queue = List.unmodifiable(queue);
    _shuffleMode = shuffleMode;
    await _playIndex(startIndex);
  }

  bool hasAnyTrack(Iterable<String> ids) {
    final target = ids.toSet();
    return _queue.any((track) => target.contains(track.id));
  }

  Future<void> _playIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final generation = ++_generation;
    _index = index;
    _loading = true;
    _playing = false;
    _error = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    final track = _queue[index];
    notifyListeners();
    try {
      final protected = <String>{track.id};
      if (index + 1 < _queue.length) protected.add(_queue[index + 1].id);
      final file = await extractTrack(track, protectedIds: protected);
      if (generation != _generation) return;
      await player.open(file.path);
      if (generation != _generation) return;
      await player.play();
      if (generation != _generation) return;
      _loading = false;
      _playing = true;
      notifyListeners();
      _prefetchNext(index);
    } catch (error) {
      if (generation != _generation) return;
      _loading = false;
      _playing = false;
      _error = 'Не удалось открыть трек ${track.title}: $error';
      notifyListeners();
    }
  }

  void _prefetchNext(int index) {
    if (index + 1 >= _queue.length) return;
    final next = _queue[index + 1];
    final protected = <String>{_queue[index].id, next.id};
    unawaited(
      extractTrack(next, protectedIds: protected).catchError((_) {
        return File('');
      }),
    );
  }

  Future<void> resume() async {
    if (!hasTrack || _loading) return;
    await player.play();
  }

  Future<void> pause() async {
    if (!hasTrack) return;
    await player.pause();
  }

  Future<void> togglePlayPause() async {
    if (_playing) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> next() async {
    if (!hasTrack) return;
    if (_index + 1 < _queue.length) {
      await _playIndex(_index + 1);
    } else {
      await player.pause();
      _playing = false;
      notifyListeners();
    }
  }

  Future<void> previous() async {
    if (_index > 0) {
      await _playIndex(_index - 1);
    } else if (hasTrack) {
      await player.seek(Duration.zero);
    }
  }

  Future<void> seek(Duration position) async {
    if (!hasTrack || _loading) return;
    await player.seek(position);
  }

  Future<void> stop() async {
    _generation++;
    await player.pause();
    _playing = false;
    _loading = false;
    _error = null;
    _index = -1;
    _queue = const [];
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    unawaited(player.dispose());
    super.dispose();
  }
}
