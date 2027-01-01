// The music player. It loads a song file and plays, pauses and jumps. It uses the
// just_audio package. LibraryController uses it for listening alone, and
// RideController uses it for group rides.
//
// The most important method is playAt: start at an exact moment on the ride's
// shared clock, so that all phones start together.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import '../models/track_info.dart';
import 'audio_engine.dart';

class JustAudioEngine implements AudioEngine {
  JustAudioEngine({int Function()? roomTimeMs})
    : _roomTimeMs = roomTimeMs ?? _wallClockMs;

  final int Function() _roomTimeMs;
  // Own interruption recovery so system auto-resume cannot race a newer
  // group pause or resume onto a speaker after earphones disconnect.
  final AudioPlayer _player = AudioPlayer(handleInterruptions: false);
  final _sessionSubscriptions = <StreamSubscription<dynamic>>[];
  bool _interrupted = false, _checkOutput = false, _resumeLocal = false;
  String? _output;
  int _routeRevision = 0;
  int _actionGeneration = 0;
  bool get needsOutputCheck => _checkOutput;
  bool get interrupted => _interrupted;
  bool get blocked => _checkOutput || _interrupted;
  bool Function()? groupActive;

  // Listens to the phone: earphones removed, or a phone call coming in. Then the
  // music stops, so it never suddenly plays from the loudspeaker.
  void bindSession(AudioSession session) {
    _sessionSubscriptions.add(
      session.becomingNoisyEventStream.listen((_) {
        _checkOutput = true;
        _resumeLocal = false;
        _hold();
      }),
    );
    _sessionSubscriptions.add(
      session.devicesChangedEventStream.listen((event) {
        // Android can report a removed output while the player is paused,
        // before a noisy-route broadcast would be delivered.
        if (event.devicesRemoved.any((device) => device.isOutput)) {
          _checkOutput = true;
          _resumeLocal = false;
          _hold();
        }
        unawaited(refreshOutput());
      }),
    );
    _sessionSubscriptions.add(
      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          _resumeLocal =
              !_checkOutput &&
              currentState.isPlaying &&
              groupActive?.call() != true;
          _interrupted = true;
          _hold();
        } else {
          _interrupted = false;
          if (event.type == AudioInterruptionType.unknown) _checkOutput = true;
          if (_resumeLocal && !blocked && groupActive?.call() != true) {
            unawaited(
              playNow(currentState.positionMs).catchError((Object _) {}),
            );
          }
          _resumeLocal = false;
          if (!_changes.isClosed) _changes.add(null);
        }
      }),
    );
    unawaited(refreshOutput());
  }

  void _hold() {
    cancelScheduledActions();
    unawaited(pause().catchError((Object _) {}));
    if (!_changes.isClosed) _changes.add(null);
  }

  void confirmOutput() {
    if (_interrupted) {
      throw StateError('Wait for the audio interruption to finish.');
    }
    _checkOutput = false;
    _changes.add(null);
  }

  Future<void> refreshOutput() async {
    final revision = ++_routeRevision;
    String? output;
    try {
      final devices = await (await AudioSession.instance).getDevices(
        includeInputs: false,
      );
      final names = devices
          .where((device) => device.isOutput && device.name.isNotEmpty)
          .map((device) => device.name)
          .toSet()
          .join(', ');
      if (names.isNotEmpty) {
        output = Platform.isIOS
            ? 'Current output · $names'
            : 'Available outputs · $names. Check the selected output in phone settings.';
      }
    } on Object {
      // Output discovery is optional. Never infer the selected Android route.
    }
    if (revision != _routeRevision || _changes.isClosed) return;
    _output = output;
    _changes.add(null);
  }

  void cancelScheduledActions() {
    ++_actionGeneration;
    _cancelPendingPlay();
  }

  final _changes = StreamController<void>.broadcast();
  Future<void> _operations = Future<void>.value();
  TrackInfo? _track;
  Timer? _playTimer;
  Completer<void>? _pendingPlay;

  // Keep an already prepared start from paying for another seek due to timer jitter.
  static const _preparedStartToleranceMs = 20;

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  TrackInfo? get currentTrack => _track;
  ProcessingState get processingState => _player.processingState;
  bool get completed => processingState == ProcessingState.completed;
  // Not true when a paused song was only dragged to its end.
  bool get finishedPlaying => completed && _track != null && _player.playing;
  Duration get bufferedPosition => _player.bufferedPosition;

  AudioPlayerState get currentState => AudioPlayerState(
    trackId: _track?.id,
    outputRouteName: _output,
    positionMs: _track == null ? 0 : _player.position.inMilliseconds,
    durationMs: _track == null ? null : _player.duration?.inMilliseconds,
    isPlaying:
        _track != null &&
        _player.playing &&
        processingState != ProcessingState.completed,
    isBuffering:
        processingState == ProcessingState.loading ||
        processingState == ProcessingState.buffering,
  );

  @override
  Stream<AudioPlayerState> get states => _watch(includePositionTicks: true);

  // The platform media session projects position from the last state update.
  Stream<AudioPlayerState> get playbackChanges => _watch();

  Stream<AudioPlayerState> _watch({bool includePositionTicks = false}) =>
      Stream.multi((output) {
        void emitState() => output.add(currentState);
        final subscriptions = <StreamSubscription<dynamic>>[
          _player.playerEventStream.listen(
            (_) => emitState(),
            onDone: output.close,
          ),
          _player.errorStream.listen(output.addError),
          _changes.stream.listen((_) => emitState(), onError: output.addError),
          if (includePositionTicks)
            _player.positionStream.listen((_) => emitState()),
        ];
        output.onCancel = () async {
          await Future.wait(
            subscriptions.map((subscription) => subscription.cancel()),
          );
        };
        emitState();
      }, isBroadcast: true);

  @override
  Future<void> load(TrackInfo track) {
    final path = track.localPath;
    if (path == null || path.isEmpty) {
      throw ArgumentError.value(track.id, 'track', 'No local audio file');
    }
    _cancelPendingPlay();
    final generation = _actionGeneration;
    return _enqueue(() async {
      if (generation != _actionGeneration) return;
      await _player.pause();
      if (generation != _actionGeneration) return;
      _track = track;
      _changes.add(null);
      try {
        await _player.setFilePath(path);
      } catch (_) {
        _track = null;
        _changes.add(null);
        await _player.stop();
        rethrow;
      }
    });
  }

  @override
  Future<void> playAt(
    int positionMs,
    int executeAtRoomMs, {
    bool restartCompleted = true,
  }) => _requestPlay(
    positionMs,
    executeAtRoomMs,
    restartCompleted: restartCompleted,
  );

  Future<void> waitForPlayback({bool acceptCompletion = false}) async {
    if (acceptCompletion && completed) return;
    if (!currentState.isPlaying || processingState != ProcessingState.ready) {
      await _player.playerStateStream
          .timeout(const Duration(seconds: 4))
          .firstWhere(
            (state) =>
                (acceptCompletion &&
                    state.processingState == ProcessingState.completed) ||
                (state.playing &&
                    state.processingState == ProcessingState.ready),
          );
    }
  }

  Future<void> playNow(int positionMs) => _requestPlay(positionMs, null);

  Future<void> _requestPlay(
    int positionMs,
    int? executeAtRoomMs, {
    bool restartCompleted = true,
  }) {
    _cancelPendingPlay();
    if (blocked) {
      return Future.error(
        StateError('Confirm your audio output while parked.'),
      );
    }
    final pending = _pendingPlay = Completer<void>();
    unawaited(
      _advancePlay(
        pending,
        positionMs,
        executeAtRoomMs,
        restartCompleted: restartCompleted,
      ),
    );
    return pending.future;
  }

  // How playAt works:
  // 1. If there is time left, jump to the right place in the song and set a timer.
  // 2. When the timer rings, start. If we are too late, first skip the lost time.
  Future<void> _advancePlay(
    Completer<void> pending,
    int positionMs,
    int? executeAtRoomMs, {
    required bool restartCompleted,
    Duration? preparedPosition,
  }) async {
    try {
      await _enqueue(() async {
        if (_pendingPlay != pending) return;
        if (_track == null) throw StateError('Load a track before playing.');
        if (!restartCompleted && completed) {
          _cancelPendingPlay();
          return;
        }

        if (executeAtRoomMs == null) {
          await _player.seek(_clampedPosition(positionMs));
        } else {
          var seekedPosition = preparedPosition;
          if (seekedPosition == null && _roomTimeMs() < executeAtRoomMs) {
            // just_audio stays in its playing state after the last sample.
            if (processingState == ProcessingState.completed) {
              await _player.pause();
              if (_pendingPlay != pending) return;
            }
            if (!_player.playing) {
              seekedPosition = _clampedPosition(positionMs);
              await _player.seek(seekedPosition);
              if (_pendingPlay != pending) return;
            }
          }

          final remainingMs = executeAtRoomMs - _roomTimeMs();
          if (remainingMs > 0) {
            _playTimer = Timer(Duration(milliseconds: remainingMs), () {
              unawaited(
                _advancePlay(
                  pending,
                  positionMs,
                  executeAtRoomMs,
                  restartCompleted: restartCompleted,
                  preparedPosition: seekedPosition,
                ),
              );
            });
            return;
          }

          if (seekedPosition == null) {
            seekedPosition = _clampedPosition(positionMs - remainingMs);
            await _player.seek(seekedPosition);
            if (_pendingPlay != pending) return;
          }

          // Recheck the clock after native preparation, which can itself run late.
          if (preparedPosition == null ||
              -remainingMs > _preparedStartToleranceMs) {
            final lateMs = math.max(0, _roomTimeMs() - executeAtRoomMs);
            final correctedPosition = _clampedPosition(positionMs + lateMs);
            if (correctedPosition != seekedPosition) {
              await _player.seek(correctedPosition);
            }
          }
        }
        if (_pendingPlay != pending) return;

        final endMs = _player.duration?.inMilliseconds;
        if (executeAtRoomMs != null &&
            endMs != null &&
            endMs > 0 &&
            positionMs + math.max(0, _roomTimeMs() - executeAtRoomMs) >=
                endMs) {
          await _player.pause();
          if (_pendingPlay != pending) return;
          await _player.seek(Duration(milliseconds: endMs));
          if (_pendingPlay != pending) return;
          _playTimer = null;
          _pendingPlay = null;
          pending.complete();
          return;
        }

        // just_audio's play future lasts until pause, stop, or completion.
        unawaited(
          _player.play().then<void>(
            (_) {},
            onError: (Object error, StackTrace stackTrace) {
              if (!_changes.isClosed) _changes.addError(error, stackTrace);
            },
          ),
        );
        _playTimer = null;
        _pendingPlay = null;
        pending.complete();
      });
    } catch (error, stackTrace) {
      if (_pendingPlay == pending) {
        _playTimer = null;
        _pendingPlay = null;
        pending.completeError(error, stackTrace);
      }
    }
  }

  @override
  Future<void> pause() {
    _cancelPendingPlay();
    final generation = _actionGeneration;
    return _enqueue(() async {
      if (generation == _actionGeneration || blocked) await _player.pause();
    });
  }

  @override
  Future<void> seekTo(int positionMs) {
    _cancelPendingPlay();
    final generation = _actionGeneration;
    return _enqueue(() async {
      if (_track == null || generation != _actionGeneration) return;
      if (processingState == ProcessingState.completed) await _player.pause();
      if (generation != _actionGeneration) return;
      await _player.seek(_clampedPosition(positionMs));
    });
  }

  @override
  Future<void> setLocalVolume(double value) {
    if (!value.isFinite) throw ArgumentError.value(value, 'value');
    return _enqueue(() => _player.setVolume(value.clamp(0.0, 1.0)));
  }

  Future<void> clear() {
    _cancelPendingPlay();
    return _enqueue(() async {
      _track = null;
      _changes.add(null);
      await _player.stop();
      await _player.clearAudioSources();
    });
  }

  Future<void> dispose() {
    cancelScheduledActions();
    return _enqueue(() async {
      for (final subscription in _sessionSubscriptions) {
        await subscription.cancel();
      }
      await _player.dispose();
      await _changes.close();
    });
  }

  Duration _clampedPosition(int positionMs) {
    final duration = _player.duration?.inMilliseconds ?? positionMs;
    return Duration(milliseconds: positionMs.clamp(0, math.max(0, duration)));
  }

  // Runs player actions one after the other, never two at the same time.
  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _operations.then((_) => operation());
    _operations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  void _cancelPendingPlay() {
    _playTimer?.cancel();
    _playTimer = null;
    _pendingPlay?.complete();
    _pendingPlay = null;
  }
}
