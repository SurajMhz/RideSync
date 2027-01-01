// The lock screen, notification and earphone buttons. A press goes to
// RideController (or to LibraryController when alone), so these buttons follow
// the same rules as the buttons in the app.

import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../models/playback_command.dart';
import '../models/track_info.dart';
import 'audio_engine.dart';
import 'just_audio_engine.dart';

typedef GroupPlaybackCommand = Future<void> Function(
  PlaybackAction action, {
  int? positionMs,
});

class RideAudioHandler extends BaseAudioHandler {
  RideAudioHandler._(
    this._engine,
    this._onGroupCommand,
    this._isSolo,
    this._onSoloPrevious,
  ) {
    _subscription = _engine.playbackChanges.listen(
      _publishState,
      onError: (Object error, StackTrace stackTrace) {
        playbackState.add(
          PlaybackState(
            processingState: AudioProcessingState.error,
            errorMessage: 'The local audio file could not be played.',
          ),
        );
      },
    );
  }

  final JustAudioEngine _engine;
  final GroupPlaybackCommand _onGroupCommand;
  final bool Function() _isSolo;
  final Future<void> Function() _onSoloPrevious;
  late final StreamSubscription<AudioPlayerState> _subscription;

  /// Call once at app startup after initializing Flutter bindings.
  static Future<RideAudioHandler> initialize({
    required JustAudioEngine engine,
    required GroupPlaybackCommand onGroupCommand,
    required bool Function() isSolo,
    required Future<void> Function() onSoloPrevious,
  }) async {
    final handler = await AudioService.init(
      builder: () =>
          RideAudioHandler._(engine, onGroupCommand, isSolo, onSoloPrevious),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.ridesync.ridesync.playback',
        androidNotificationChannelName: 'RideSync playback',
        androidStopForegroundOnPause: false,
      ),
    );
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    engine.bindSession(session);
    return handler;
  }

  void setQueue(Iterable<TrackInfo> tracks) {
    queue.add(List.unmodifiable(tracks.map(_asMediaItem)));
    _publishState(_engine.currentState);
  }

  @override
  Future<void> play() => _onGroupCommand(PlaybackAction.play);

  @override
  Future<void> pause() => _onGroupCommand(PlaybackAction.pause);

  @override
  Future<void> stop() => pause();

  @override
  Future<void> seek(Duration position) =>
      _onGroupCommand(PlaybackAction.seek, positionMs: position.inMilliseconds);

  @override
  Future<void> skipToNext() => _onGroupCommand(PlaybackAction.next);

  @override
  Future<void> skipToPrevious() async {
    if (_isSolo()) await _onSoloPrevious();
  }

  Future<void> dispose() => _subscription.cancel();

  // Tells the phone what is playing and which buttons to show.
  void _publishState(AudioPlayerState state) {
    final track = _engine.currentTrack;
    final items = queue.value;
    final index = items.indexWhere((item) => item.id == track?.id);
    // Solo playlists can loop, so both skip buttons stay in place.
    final solo = track != null && _isSolo();
    final hasNext = solo || (index >= 0 && index < items.length - 1);
    final item = track == null ? null : _asMediaItem(track, state.durationMs);
    final previous = mediaItem.valueOrNull;
    if (previous?.id != item?.id ||
        previous?.title != item?.title ||
        previous?.artist != item?.artist ||
        previous?.duration != item?.duration) {
      mediaItem.add(item);
    }

    playbackState.add(
      PlaybackState(
        controls: [
          if (solo) MediaControl.skipToPrevious,
          if (track != null)
            state.isPlaying ? MediaControl.pause : MediaControl.play,
          if (hasNext) MediaControl.skipToNext,
        ],
        androidCompactActionIndices: track == null
            ? null
            : [0, if (hasNext) 1, if (solo) 2],
        systemActions: {if (item?.duration != null) MediaAction.seek},
        processingState: switch (_engine.processingState) {
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        },
        playing: state.isPlaying,
        updatePosition: Duration(milliseconds: state.positionMs),
        bufferedPosition: _engine.bufferedPosition,
        queueIndex: index < 0 ? null : index,
      ),
    );
  }

  static MediaItem _asMediaItem(TrackInfo track, [int? durationMs]) {
    final duration = durationMs ?? track.durationMs;
    return MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist.isEmpty ? null : track.artist,
      duration: duration > 0 ? Duration(milliseconds: duration) : null,
    );
  }
}
