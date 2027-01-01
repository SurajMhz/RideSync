// A full picture of a ride at one moment: the riders, the songs, which song is
// playing and where it is. A phone that missed messages only needs the newest
// snapshot to catch up. The transports receive snapshots, RideController follows
// them and the screens show them.
//
// A snapshot never changes. The "with..." methods return a changed copy, so no
// other part of the app can be surprised by a change.

import 'playback_command.dart';
import 'track_info.dart';

enum RideMode { online, nearby }

enum TrackTransferStatus { transferring, declined }

class RideSnapshot {
  RideSnapshot({
    required this.sessionId,
    required this.mode,
    required this.hostId,
    this.backupHostId,
    required this.epoch,
    required this.sequence,
    required Iterable<TrackInfo> queue,
    required this.currentTrackId,
    required this.positionMs,
    required this.isPlaying,
    required Iterable<String> participantIds,
    Map<String, Iterable<int>> readyTrackIndexes = const {},
    Map<String, Map<int, TrackTransferStatus>> trackTransfers = const {},
  }) : queue = List.unmodifiable(queue),
       participantIds = List.unmodifiable(participantIds),
       readyTrackIndexes = Map.unmodifiable({
         for (final entry in readyTrackIndexes.entries)
           entry.key: Set<int>.unmodifiable(entry.value),
       }),
       trackTransfers = Map.unmodifiable({
         for (final entry in trackTransfers.entries)
           entry.key: Map<int, TrackTransferStatus>.unmodifiable(entry.value),
       });

  final String sessionId;
  final RideMode mode;
  final String hostId;
  final String? backupHostId;
  final int epoch;
  final int sequence;
  final List<TrackInfo> queue;
  final String? currentTrackId;
  final int positionMs;
  final bool isPlaying;
  final List<String> participantIds;
  // For each rider, the positions in the queue of the songs they have.
  // Indices keep the readiness matrix compact inside the nearby snapshot.
  final Map<String, Set<int>> readyTrackIndexes;
  final Map<String, Map<int, TrackTransferStatus>> trackTransfers;

  // A queue ID identifies a song in this ride. The file on a particular
  // phone can have a different ID, so RideController matches it by hash.
  TrackInfo? get currentTrack => trackById(currentTrackId);

  TrackInfo? trackById(String? id) {
    if (id == null) return null;
    for (final track in queue) {
      if (track.id == id) return track;
    }
    return null;
  }

  /// The group queue wraps around. The player disables the skip action for
  /// a single song, but the host can still resolve any valid queue.
  TrackInfo? get nextTrack {
    final index = queue.indexWhere((track) => track.id == currentTrackId);
    if (index < 0) return null;
    return queue[(index + 1) % queue.length];
  }

  factory RideSnapshot.fromJson(Map<String, Object?> json) => RideSnapshot(
    sessionId: json['sessionId'] as String,
    mode: RideMode.values.byName(json['mode'] as String),
    hostId: json['hostId'] as String,
    backupHostId: json['backupHostId'] as String?,
    epoch: json['epoch'] as int,
    sequence: json['sequence'] as int,
    queue: (json['queue'] as List<Object?>).map(
      (track) => TrackInfo.fromJson(track as Map<String, Object?>),
    ),
    currentTrackId: json['currentTrackId'] as String?,
    positionMs: json['positionMs'] as int,
    isPlaying: json['isPlaying'] as bool,
    participantIds: (json['participantIds'] as List<Object?>).cast<String>(),
    readyTrackIndexes:
        (json['readyTrackIndexes'] as Map<String, Object?>? ??
                const <String, Object?>{})
            .map((id, items) => MapEntry(id, (items as List).cast<int>())),
    trackTransfers: readTrackTransfers(json['trackTransfers']),
  );

  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'mode': mode.name,
    'hostId': hostId,
    if (backupHostId != null) 'backupHostId': backupHostId,
    'epoch': epoch,
    'sequence': sequence,
    'queue': queue.map((track) => track.toJson()).toList(),
    'currentTrackId': currentTrackId,
    'positionMs': positionMs,
    'isPlaying': isPlaying,
    'participantIds': participantIds,
    if (readyTrackIndexes.isNotEmpty)
      'readyTrackIndexes': readyTrackIndexes.map(
        (id, indexes) => MapEntry(id, indexes.toList()),
      ),
    if (trackTransfers.isNotEmpty) 'trackTransfers': encodeTrackTransfers(),
  };

  // Bluetooth messages must be small. One number says two things: 3 means "song 3
  // is being sent" and -3 means "song 3 was declined".
  // Signed 1-based indexes fit in the existing bounded nearby control frame.
  Map<String, List<int>> encodeTrackTransfers() => trackTransfers.map(
    (id, stages) => MapEntry(id, [
      for (final entry in stages.entries)
        entry.value == TrackTransferStatus.transferring
            ? entry.key + 1
            : -(entry.key + 1),
    ]),
  );

  static Map<String, Map<int, TrackTransferStatus>> readTrackTransfers(
    Object? encoded,
  ) => (encoded as Map<String, Object?>? ?? const {}).map(
    (id, values) => MapEntry(id, {
      for (final value in (values as List).cast<int>())
        if (value != 0)
          value.abs() - 1: value > 0
              ? TrackTransferStatus.transferring
              : TrackTransferStatus.declined,
    }),
  );

  /// Availability reports carry a cached playhead. Keep the timeline and
  /// its anchor unchanged when applying membership or readiness alone.
  RideSnapshot withAvailability(RideSnapshot source) => RideSnapshot(
    sessionId: sessionId,
    mode: mode,
    hostId: hostId,
    backupHostId: backupHostId,
    epoch: epoch,
    sequence: sequence,
    queue: queue,
    currentTrackId: currentTrackId,
    positionMs: positionMs,
    isPlaying: isPlaying,
    participantIds: source.participantIds,
    readyTrackIndexes: source.readyTrackIndexes,
    trackTransfers: source.trackTransfers,
  );

  RideSnapshot withPlayback({
    required bool playing,
    required int position,
    int? nextSequence,
    String? trackId,
  }) => RideSnapshot(
    sessionId: sessionId,
    mode: mode,
    hostId: hostId,
    backupHostId: backupHostId,
    epoch: epoch,
    sequence: nextSequence ?? sequence,
    queue: queue,
    currentTrackId: trackId ?? currentTrackId,
    positionMs: position,
    isPlaying: playing,
    participantIds: participantIds,
    readyTrackIndexes: readyTrackIndexes,
    trackTransfers: trackTransfers,
  );

  bool isTrackReady(String participantId, String trackId) {
    final index = queue.indexWhere((track) => track.id == trackId);
    return index >= 0 &&
        participantIds.contains(participantId) &&
        (readyTrackIndexes[participantId]?.contains(index) ?? false);
  }

  bool everyoneReady(String trackId) =>
      participantIds.isNotEmpty &&
      participantIds.every((id) => isTrackReady(id, trackId));

  /// Checks the next authoritative command against the latest room state.
  /// The sequence continues to increase across host handoffs.
  bool acceptsCommand(PlaybackCommand command) =>
      command.sessionId == sessionId &&
      command.epoch >= epoch &&
      command.sequence > sequence &&
      participantIds.contains(command.actorId);
}
