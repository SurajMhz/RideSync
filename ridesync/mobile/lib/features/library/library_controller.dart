// The music on this phone and how it plays outside a group ride.
// Songs come from TrackRepository, order from SoloQueue, sound from
// JustAudioEngine. RideController sets [groupActive] while a group ride owns
// the player, which turns every solo command here into a no-op.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../../core/audio/just_audio_engine.dart';
import '../../core/models/playback_command.dart';
import '../../core/models/track_info.dart';
import 'solo_queue.dart';
import 'track_repository.dart';

class LibraryController extends ChangeNotifier {
  LibraryController(this._repository, this._engine, this._memory) {
    _playback = _engine.playbackChanges.listen(
      (state) {
        if (_engine.finishedPlaying) unawaited(_playNextSong());
        if (_wasPlaying && !state.isPlaying) _remember();
        _wasPlaying = state.isPlaying;
      },
      // RideController listens to the same engine and shows its errors.
      onError: (Object _) {},
    );
    // Android can close the app without warning, so save the place regularly.
    _autosave = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_wasPlaying) _remember();
    });
  }

  final TrackRepository _repository;
  final JustAudioEngine _engine;
  final SoloMemory _memory;
  late final StreamSubscription<void> _playback;
  late final Timer _autosave;
  bool _wasPlaying = false;
  List<TrackInfo> _tracks = const [];
  List<String> _damaged = const [];
  List<String> get damaged => _damaged;
  bool groupActive = false;
  Future<void> _localCommands = Future<void>.value();
  int _refreshRevision = 0;
  bool _disposed = false;

  SoloQueue _solo = SoloQueue(const []);
  // Where to start the current song when the player has nothing loaded yet.
  int _resumeAtMs = 0;

  List<TrackInfo> get tracks => _tracks;
  SoloQueue get solo => _solo;
  TrackInfo? get soloTrack => _track(_solo.current);
  bool get _soloLoaded =>
      _solo.current != null && _engine.currentTrack?.sha256 == _solo.current;
  int get soloPositionMs =>
      _soloLoaded ? _engine.currentState.positionMs : _resumeAtMs;

  /// True after reopening the app with an unfinished solo playlist.
  bool get canContinueSolo => soloTrack != null && _engine.currentTrack == null;

  Future<void> refresh() async {
    final revision = ++_refreshRevision;
    final library = await _repository.inspectLibrary();
    if (_disposed || revision != _refreshRevision) return;
    _tracks = library.tracks;
    _damaged = library.damaged;
    _dropRemovedSongs();
    notifyListeners();
  }

  /// Call once at startup, after the first [refresh].
  Future<void> restoreSolo() async {
    final saved = await _memory.load();
    if (_disposed || saved == null || _solo.length > 0) return;
    _solo = saved.queue;
    _resumeAtMs = saved.positionMs;
    _dropRemovedSongs();
    notifyListeners();
  }

  void _dropRemovedSongs() {
    final current = _solo.current;
    _solo.keepOnly({for (final track in _tracks) track.sha256});
    if (_solo.current != current) _resumeAtMs = 0;
  }

  Future<ImportResult> importFiles() async {
    final result = await _repository.importFiles();
    if (result.tracks.isNotEmpty) await refresh();
    return result;
  }

  Future<void> deleteTrack(String id) => _runLocally(() async {
    if (_engine.currentTrack?.id == id) await _engine.clear();
    await _repository.deleteTrack(id);
    await refresh();
  });

  Future<void> playTrack(String id) => _runLocally(() async {
    _follow(_tracks.firstWhere((track) => track.id == id).sha256);
    await _openCurrent(play: true);
  });

  /// Picks the songs for a solo ride without starting them. Picking the same
  /// songs again keeps the current place.
  Future<void> prepareSolo(Iterable<TrackInfo> selected) =>
      _runLocally(() async {
        final ids = [for (final track in selected) track.sha256];
        if (_solo.hasSameSongs(ids)) return;
        final playing = _engine.currentTrack?.sha256;
        if (playing != null && !ids.contains(playing)) await _engine.clear();
        _solo = SoloQueue(
          ids,
          current: playing,
          shuffle: _solo.shuffle,
          repeat: _solo.repeat,
        );
        _resumeAtMs = 0;
        _soloChanged();
      });

  void setShuffle(bool value) {
    _solo.shuffle = value;
    _soloChanged();
  }

  void setRepeat(SoloRepeat value) {
    _solo.repeat = value;
    _soloChanged();
  }

  /// Use only when the app is outside a ride.
  Future<void> submitLocalPlaybackAction(
    PlaybackAction action, {
    int? positionMs,
  }) => _runLocally(() async {
    final state = _engine.currentState;
    final completed = _engine.processingState == ProcessingState.completed;
    switch (action) {
      case PlaybackAction.play:
        if (state.isPlaying && positionMs == null) return;
        if (state.trackId == null) {
          if (soloTrack == null && _tracks.isNotEmpty) {
            _follow(_tracks.first.sha256);
          }
          if (soloTrack != null) {
            await _openCurrent(play: true, atMs: positionMs ?? _resumeAtMs);
          }
        } else if (!groupActive) {
          await _engine.playNow(
            positionMs ?? (completed ? 0 : state.positionMs),
          );
        }
      case PlaybackAction.pause:
        await _engine.pause();
      case PlaybackAction.seek:
        if (positionMs == null) return;
        if (state.trackId == null) {
          _resumeAtMs = positionMs;
          _soloChanged();
        } else {
          await _engine.seekTo(positionMs);
        }
      case PlaybackAction.next:
        _followLoadedSong();
        if (_solo.next()) {
          await _openCurrent(play: state.isPlaying || completed);
        }
    }
  });

  /// Like most players: restarts the song first, then goes back one. Group
  /// rides have no "previous", so this isn't part of [PlaybackAction].
  Future<void> previous() => _runLocally(() async {
    final state = _engine.currentState;
    _followLoadedSong();
    if (state.trackId != null && state.positionMs > 3000) {
      await _engine.seekTo(0);
      return;
    }
    _solo.previous();
    if (soloTrack != null) await _openCurrent(play: state.isPlaying);
  });

  Future<void> setLocalVolume(double volume) => _engine.setLocalVolume(volume);

  @override
  void dispose() {
    _disposed = true;
    _autosave.cancel();
    unawaited(_playback.cancel());
    super.dispose();
  }

  /// Runs when a song ends. An unreadable file is skipped, so one bad song
  /// can't leave the rider in silence.
  Future<void> _playNextSong() => _runLocally(() async {
    // A finished song reports more than once; only the first report counts.
    if (!_engine.finishedPlaying) return;
    _followLoadedSong();
    for (var left = _solo.length; left > 0; left--) {
      final more = _solo.next(finished: true);
      if (!more) _solo.restart();
      try {
        await _openCurrent(play: more);
        return;
      } on Object {
        if (_engine.blocked) return;
      }
    }
  });

  Future<void> _openCurrent({required bool play, int atMs = 0}) async {
    final track = soloTrack;
    if (track == null) throw StateError('That song is no longer here.');
    _resumeAtMs = atMs;
    await _engine.load(track);
    _soloChanged();
    if (play && !groupActive) await _engine.playNow(atMs);
  }

  void _followLoadedSong() {
    final loaded = _engine.currentTrack?.sha256;
    if (loaded != null) _follow(loaded);
  }

  /// Makes [id] the current song. A song outside the playlist, such as one
  /// left over from a group ride, continues through the whole library.
  void _follow(String id) {
    if (_solo.contains(id)) {
      _solo.current = id;
    } else {
      _solo = SoloQueue(
        [for (final track in _tracks) track.sha256],
        current: id,
        shuffle: _solo.shuffle,
        repeat: _solo.repeat,
      );
    }
  }

  TrackInfo? _track(String? id) =>
      _tracks.where((track) => track.sha256 == id).firstOrNull;

  void _soloChanged() {
    _remember();
    if (!_disposed) notifyListeners();
  }

  void _remember() {
    if (groupActive || _disposed || _solo.length == 0) return;
    unawaited(_memory.save(_solo, _engine.completed ? 0 : soloPositionMs));
  }

  Future<void> _runLocally(Future<void> Function() command) {
    final result = _localCommands.then((_) async {
      if (groupActive || _disposed) return;
      await command();
    });
    _localCommands = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }
}
