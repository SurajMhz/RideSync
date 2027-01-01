// Run with flutter test test/group_playback_test.dart from mobile/.
// These are the Nearby host's decisions, with no radio or audio device.
import 'package:flutter_test/flutter_test.dart';
import 'package:ridesync/core/models/playback_command.dart';
import 'package:ridesync/core/models/ride_snapshot.dart';
import 'package:ridesync/core/models/track_info.dart';
import 'package:ridesync/core/ride/group_playback.dart';

TrackInfo song(int number) => TrackInfo(
  id: 'song$number',
  title: 'Song $number',
  artist: 'Test',
  durationMs: 60000,
  sha256: '$number' * 64,
  fileSizeBytes: 1000,
);

RideSnapshot ride({Set<int> guestFiles = const {0, 1, 2}}) => RideSnapshot(
  sessionId: 'ride',
  mode: RideMode.nearby,
  hostId: 'host',
  epoch: 1,
  sequence: 0,
  queue: [song(1), song(2), song(3)],
  currentTrackId: 'song1',
  positionMs: 2000,
  isPlaying: true,
  participantIds: ['host', 'guest'],
  readyTrackIndexes: {
    'host': {0, 1, 2},
    'guest': guestFiles,
  },
);

PlaybackCommand request(PlaybackAction action, {int? positionMs}) =>
    PlaybackCommand(
      sessionId: 'ride',
      epoch: 1,
      sequence: 1,
      actorId: 'guest',
      action: action,
      positionMs: positionMs,
      executeAtRoomMs: 3400,
    );

void main() {
  test(
    'Next checks the destination song before changing the queue position',
    () {
      final missing = ride(guestFiles: {0});
      final skip = request(PlaybackAction.next);
      expect(() => planPlayback(missing, skip), throwsStateError);
      expect(missing.currentTrack?.id, 'song1');
      expect(missing.sequence, 0);

      final ready = ride(guestFiles: {0, 1});
      final next = planPlayback(ready, skip);
      expect(next.currentTrack?.id, 'song2');
      expect(next.positionMs, 0);
      expect(next.isPlaying, isTrue);
      expect(next.sequence, 1);
      expect(ready.currentTrack?.id, 'song1');
    },
  );

  test('Next wraps to the first song and keeps a paused ride paused', () {
    final last = ride().withPlayback(
      trackId: 'song3',
      position: 5000,
      playing: false,
      nextSequence: 7,
    );
    final first = planPlayback(last, request(PlaybackAction.next));
    expect(first.currentTrack?.id, 'song1');
    expect(first.isPlaying, isFalse);
    expect(first.sequence, 8);
  });

  test(
    'Pause holds the projected position and Play checks the current file',
    () {
      final paused = planPlayback(
        ride(guestFiles: {1}),
        request(PlaybackAction.pause),
      );
      expect(paused.positionMs, 2000);
      expect(paused.isPlaying, isFalse);
      expect(
        () => planPlayback(paused, request(PlaybackAction.play)),
        throwsStateError,
      );
    },
  );

  test('Seek stops at the end and Play restarts', () {
    final end = planPlayback(
      ride(),
      request(PlaybackAction.seek, positionMs: 90000),
    );
    expect(end.positionMs, 60000);
    expect(end.isPlaying, isFalse);
    final restart = planPlayback(end, request(PlaybackAction.play));
    expect(restart.positionMs, 0);
    expect(restart.isPlaying, isTrue);
  });

  test('An unknown song cannot silently skip to the first song', () {
    final broken = ride().withPlayback(
      trackId: 'unknown',
      position: 0,
      playing: false,
    );
    expect(broken.currentTrack, isNull);
    expect(broken.nextTrack, isNull);
    expect(
      () => planPlayback(broken, request(PlaybackAction.next)),
      throwsStateError,
    );
  });
}
