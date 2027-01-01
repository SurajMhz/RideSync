// Fixed device state for widget tests. The library and solo queue are real.
// Stand in for the device player, disk and network so no plugin is required.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:ridesync/core/audio/audio_engine.dart';
import 'package:ridesync/core/audio/just_audio_engine.dart';
import 'package:ridesync/core/models/ride_snapshot.dart';
import 'package:ridesync/core/models/track_info.dart';
import 'package:ridesync/core/ride/ride_controller.dart';
import 'package:ridesync/core/transport/ride_transport.dart';
import 'package:ridesync/features/library/library_controller.dart';
import 'package:ridesync/features/library/solo_queue.dart';
import 'package:ridesync/features/library/track_repository.dart';
import 'package:ridesync/features/library/track_transfer_service.dart';
import 'package:ridesync/features/solo/ride_recorder.dart';

class RideFixture {
  RideFixture({
    List<String> titles = const ['First Light', 'Switchbacks', 'Blue Hour'],
  }) {
    tracks = [
      for (final (index, title) in titles.indexed)
        TrackInfo(
          id: 'song$index',
          title: title,
          artist: 'RideSync',
          durationMs: 58000,
          sha256: 'song$index',
          fileSizeBytes: 1000,
        ),
    ];
    library = LibraryController(_Files(tracks), engine, _Memory());
    controller = FixtureController(library, engine);
  }
  late final List<TrackInfo> tracks;
  late final LibraryController library;
  late final FixtureController controller;
  final recorder = FixtureRecorder();
  final engine = FixturePlayer();

  Future<void> init() => library.refresh();
  void dispose() {
    controller.dispose();
    library.dispose();
    recorder.dispose();
  }
}

class FixtureRecorder extends RideRecorder {
  @override
  bool recording = false;
}

class _Files extends Fake implements TrackRepository {
  _Files(this.tracks);
  final List<TrackInfo> tracks;
  @override
  Future<({List<TrackInfo> tracks, List<String> damaged})>
  inspectLibrary() async => (tracks: tracks, damaged: const <String>[]);
}

class _Memory extends Fake implements SoloMemory {
  @override
  Future<void> save(SoloQueue queue, int positionMs) async {}
}

class FixturePlayer extends Fake implements JustAudioEngine {
  @override
  Stream<AudioPlayerState> get playbackChanges => const Stream.empty();
  @override
  bool get completed => false;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  TrackInfo? currentTrack;
  @override
  AudioPlayerState currentState = const AudioPlayerState(
    positionMs: 0,
    isPlaying: false,
    isBuffering: false,
  );
  @override
  Future<void> load(TrackInfo track) async => currentTrack = track;
  @override
  Future<void> playNow(int positionMs) async {
    currentState = AudioPlayerState(
      trackId: currentTrack?.id,
      positionMs: positionMs,
      isPlaying: true,
      isBuffering: false,
    );
  }
}

class FixtureController extends ChangeNotifier implements RideController {
  FixtureController(this._library, this._engine);
  final LibraryController _library;
  final FixturePlayer _engine;
  @override
  RideSnapshot? snapshot;
  @override
  bool get isActive => snapshot != null;
  @override
  String? participantId;
  @override
  String riderName(String id) =>
      id == participantId ? 'You · Rider 123456' : 'Rider 987654';
  @override
  bool get canEditRideServer => true;
  @override
  Uri get onlineServerUrl => Uri.parse('ws://10.0.2.2:8080');
  @override
  List<TrackInfo> get localTracks => _library.tracks;
  @override
  List<String> get damagedTracks => const [];
  @override
  bool needsOutputCheck = false;
  @override
  bool get interrupted => false;
  @override
  bool get checkingOutput => false;
  @override
  bool get ending => false;
  @override
  bool isCheckingTrack(String participantId, String sha256) => false;
  @override
  TrackTransferOffer? get receivingOffer => null;
  @override
  bool get receivingBytes => false;
  @override
  String newNearbySessionId() => 'test-session';
  final creating = Completer<void>();
  @override
  Future<void> createRide(
    RideMode mode,
    List<TrackInfo> selectedTracks, {
    String? nearbySessionId,
    String? nearbyBackupDescriptor,
  }) => creating.future;

  final _events = StreamController<RideControllerState>.broadcast();
  @override
  Stream<RideControllerState> get events => _events.stream;
  @override
  void dispose() {
    unawaited(_events.close());
    super.dispose();
  }

  void showGroup({
    bool ready = true,
    bool host = true,
    bool declined = false,
    RideMode mode = RideMode.nearby,
    List<TrackInfo>? queue,
  }) {
    participantId = host ? 'host' : 'guest';
    final songs = queue ?? localTracks;
    final indexes = List.generate(songs.length, (i) => i);
    snapshot = RideSnapshot(
      sessionId: 'session',
      mode: mode,
      hostId: 'host',
      epoch: 1,
      sequence: 1,
      queue: songs,
      currentTrackId: songs.first.id,
      positionMs: 0,
      isPlaying: false,
      participantIds: ['host', 'guest'],
      trackTransfers: {
        if (declined) 'guest': {0: TrackTransferStatus.declined},
      },
      readyTrackIndexes: {'host': indexes, 'guest': ready ? indexes : <int>[]},
    );
    _events.add(state);
  }

  @override
  RideControllerState get state => RideControllerState(
    snapshot: snapshot,
    connectionStatus: isActive
        ? RideConnectionStatus.connected
        : RideConnectionStatus.disconnected,
    hasFreshSnapshot: isActive,
    isHost: isActive && snapshot?.hostId == participantId,
    canStart: snapshot?.everyoneReady(snapshot!.currentTrackId!) ?? false,
    canOpenPlayer: false,
    errorMessage: null,
    syncMessage: null,
    inviteCode: snapshot?.mode == RideMode.online
        ? '1234567890abcdefghijkl'
        : null,
    nearbyInvitePayload: snapshot?.mode == RideMode.nearby
        ? 'nearby-invite'
        : null,
    nearbyStatus: null,
    backupMessage: null,
    backupRosterCurrent: false,
    backupHostLost: false,
    backupSecondsRemaining: 10,
    incomingOffers: const [],
    directNearbyPeerIds: const [],
    audioState: _engine.currentState,
    localVolume: 1,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
