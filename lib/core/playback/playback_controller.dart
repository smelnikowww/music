import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../state/music_config.dart';
import '../state/music_library.dart';
import 'audio_player_adapter.dart';

enum PlaybackMode { sequential, shuffle }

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
          final action = _repeatCurrent && _index >= 0
              ? _playIndex(_index)
              : next();
          unawaited(action.whenComplete(() => _handlingCompleted = false));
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
  PlaybackMode _mode = PlaybackMode.sequential;
  bool _repeatCurrent = false;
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
  PlaybackMode get mode => _mode;
  bool get shuffleMode => _mode == PlaybackMode.shuffle;
  bool get repeatCurrent => _repeatCurrent;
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
    _mode = PlaybackMode.sequential;
    await _startQueue(order);
  }

  Future<void> shuffleAll(MusicLibrary library) async {
    final order = library.playOrder();
    if (order.isEmpty) return;
    _mode = PlaybackMode.shuffle;
    await _startQueue(_shuffled(order));
  }

  Future<void> playFromTrack(TrackMeta track, MusicLibrary library) async {
    final order = library.playOrder();
    if (_mode == PlaybackMode.shuffle) {
      final queue = _shuffled(order);
      final index = queue.indexWhere((item) => item.id == track.id);
      if (index > 0) {
        final current = queue.removeAt(index);
        queue.insert(0, current);
      }
      if (queue.isEmpty) {
        await _startQueue([track]);
      } else {
        await _startQueue(queue);
      }
      return;
    }
    final index = order.indexWhere((item) => item.id == track.id);
    if (index == -1) {
      await _startQueue([track]);
    } else {
      await _startQueue(order, startIndex: index);
    }
  }

  Future<void> setMode(PlaybackMode mode, MusicLibrary library) async {
    if (_mode == mode) return;
    _mode = mode;
    final track = currentTrack;
    if (track != null && _index >= 0 && _index < _queue.length) {
      if (mode == PlaybackMode.sequential) {
        final order = library.playOrder();
        final index = order.indexWhere((item) => item.id == track.id);
        _queue = List.unmodifiable(order);
        _index = index == -1 ? 0 : index;
      } else {
        final shuffled = _shuffled(library.playOrder());
        final index = shuffled.indexWhere((item) => item.id == track.id);
        if (index > 0) {
          final current = shuffled.removeAt(index);
          shuffled.insert(0, current);
        }
        _queue = List.unmodifiable(shuffled);
        _index = 0;
      }
      notifyListeners();
      if (!_loading) _prefetchNext(_index);
    } else {
      notifyListeners();
    }
  }

  void setRepeatCurrent(bool enabled) {
    if (_repeatCurrent == enabled) return;
    _repeatCurrent = enabled;
    notifyListeners();
  }

  void toggleRepeatCurrent() => setRepeatCurrent(!_repeatCurrent);

  List<TrackMeta> _shuffled(List<TrackMeta> order) {
    final shuffled = List<TrackMeta>.from(order);
    if (shuffled.length > 1) {
      final random = Random();
      for (var i = shuffled.length - 1; i > 0; i--) {
        final j = random.nextInt(i + 1);
        final tmp = shuffled[i];
        shuffled[i] = shuffled[j];
        shuffled[j] = tmp;
      }
    }
    return shuffled;
  }

  Future<void> _startQueue(List<TrackMeta> queue, {int startIndex = 0}) async {
    _queue = List.unmodifiable(queue);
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
