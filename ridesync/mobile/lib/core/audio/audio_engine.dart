// What a music player must be able to do. JustAudioEngine is the real player.
// "abstract interface" means: only a list of methods, with no code in them.

import '../models/track_info.dart';

class AudioPlayerState {
  const AudioPlayerState({
    this.trackId,
    required this.positionMs,
    this.durationMs,
    required this.isPlaying,
    required this.isBuffering,
    this.outputRouteName,
  });

  final String? trackId;
  final int positionMs;
  final int? durationMs;
  final bool isPlaying;
  final bool isBuffering;
  final String? outputRouteName;
}

abstract interface class AudioEngine {
  Future<void> load(TrackInfo track);
  // Start at this position in the song, at this moment on the ride's shared clock.
  Future<void> playAt(int positionMs, int executeAtRoomMs);
  Future<void> pause();
  Future<void> seekTo(int positionMs);
  Future<void> setLocalVolume(double value);
  Stream<AudioPlayerState> get states;
}
