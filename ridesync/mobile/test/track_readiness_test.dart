// Checks lib/features/ride_lobby/track_readiness.dart: the lobby must tell
// "still checking this phone's files" apart from "this track is missing".
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ridesync/core/models/ride_snapshot.dart';
import 'package:ridesync/core/models/track_info.dart';
import 'package:ridesync/features/library/track_repository.dart';
import 'package:ridesync/features/ride_lobby/track_readiness.dart';

class _Repository implements TrackRepository {
  final scan = Completer<Set<String>>();
  bool unreadable = false;

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  Future<Set<String>> verifiedHashes(
    Iterable<TrackInfo> queue, {
    void Function()? onReadFailure,
  }) {
    if (unreadable) onReadFailure?.call();
    return scan.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _here = 'a' * 64, _absent = 'b' * 64;

RideSnapshot _snapshot([Map<String, Set<int>> ready = const {}]) =>
    RideSnapshot(
      sessionId: 'ride',
      mode: RideMode.online,
      hostId: 'me',
      epoch: 1,
      sequence: 0,
      queue: [
        for (final hash in [_here, _absent])
          TrackInfo.fromJson({
            'id': hash,
            'sha256': hash,
            'title': 'Song',
            'artist': '',
            'durationMs': 1000,
            'fileSizeBytes': 1,
          }),
      ],
      currentTrackId: _here,
      positionMs: 0,
      isPlaying: false,
      participantIds: ['me', 'friend'],
      readyTrackIndexes: ready,
    );

void main() {
  late _Repository repository;
  late LocalTrackAvailability availability;
  late int changes;

  setUp(() {
    changes = 0;
    repository = _Repository();
    availability = LocalTrackAvailability(repository)
      ..addListener(() => changes++);
    addTearDown(availability.reset);
  });

  TrackReadinessState? status(
    String hash, {
    String rider = 'me',
    RideSnapshot? snapshot,
  }) => TrackReadiness(
    snapshot ?? _snapshot(),
    isChecking: (id, hash) => id == 'me' && availability.isChecking(hash),
  ).status(rider, hash);

  test('a track is missing only once the file check says so', () async {
    availability.observe(_snapshot(), 'socket', 'me', (_) {});
    await pumpEventQueue();
    expect(status(_here), TrackReadinessState.checking);
    expect(status(_absent), TrackReadinessState.checking);
    expect(status(_here, rider: 'friend'), TrackReadinessState.missing);

    repository.scan.complete({_here});
    await pumpEventQueue();
    expect(changes, 1, reason: 'the lobby must redraw without a server event');
    expect(status(_absent), TrackReadinessState.missing);
    // Found here, but the ride has not confirmed it yet.
    expect(status(_here), TrackReadinessState.checking);
    expect(
      status(
        _here,
        snapshot: _snapshot({
          'me': {0},
        }),
      ),
      TrackReadinessState.ready,
    );
  });

  test('an unreadable file does not stay on checking', () async {
    repository
      ..unreadable = true
      ..scan.complete({});
    availability.observe(_snapshot(), 'socket', 'me', (_) {});
    await pumpEventQueue();
    expect(status(_here), TrackReadinessState.missing);
  });
}
