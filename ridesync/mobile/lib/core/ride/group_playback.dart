// The Nearby host calls this after choosing a time for the command.
// The Online server has the same four rules in room_manager.ts.
import 'dart:math' as math;

import '../models/playback_command.dart';
import '../models/ride_snapshot.dart';

/// [projected] shows where the song will be when the command takes effect.
/// Return a proposal so the host can confirm it with a backup before publishing.
RideSnapshot planPlayback(RideSnapshot projected, PlaybackCommand request) {
  final current = projected.currentTrack;
  if (current == null) throw StateError('No current track in the shared queue');

  var track = current;
  var position = projected.positionMs;
  var playing = projected.isPlaying;
  switch (request.action) {
    case PlaybackAction.play:
      if (position == track.durationMs) position = 0;
      playing = true;
    case PlaybackAction.pause:
      playing = false;
    case PlaybackAction.seek:
      final target = request.positionMs;
      if (target == null || target < 0) {
        throw StateError('Invalid seek position');
      }
      position = math.min(target, track.durationMs);
    case PlaybackAction.next:
      // A valid current track always has a successor, even at the end.
      track = projected.nextTrack!;
      position = 0;
  }

  // Next needs the destination file even if the group is paused.
  if ((request.action == PlaybackAction.play ||
          request.action == PlaybackAction.next) &&
      !projected.everyoneReady(track.id)) {
    throw StateError('Waiting for all nearby riders to have this track');
  }
  return projected.withPlayback(
    trackId: track.id,
    position: position,
    playing: playing && position < track.durationMs,
    nextSequence: projected.sequence + 1,
  );
}
