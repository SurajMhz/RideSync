// One button press in a group ride: play, pause, seek (jump) or next.
// RideController makes one, a transport sends it, and the host or the server
// sends it back to everyone with the exact time to run it.

enum PlaybackAction { play, pause, seek, next }

class PlaybackCommand {
  const PlaybackCommand({
    required this.sessionId,
    required this.epoch,
    required this.sequence,
    required this.actorId,
    required this.action,
    required this.executeAtRoomMs,
    this.trackId,
    this.positionMs,
    this.isPlaying,
  });

  final String sessionId;
  // epoch goes up by 1 when the ride gets a new host. sequence goes up by 1 with
  // every accepted command. Together they show which command is the newest.
  final int epoch;
  final int sequence;
  final String actorId;
  final PlaybackAction action;
  final String? trackId;
  final int? positionMs;
  // When all phones do it, on the ride's shared clock ("room time").
  final int executeAtRoomMs;
  // Only authorities supply the resulting state, including on seeks/skips.
  final bool? isPlaying;

  factory PlaybackCommand.fromJson(Map<String, Object?> json) =>
      PlaybackCommand(
        sessionId: json['sessionId'] as String,
        epoch: json['epoch'] as int,
        sequence: json['sequence'] as int,
        actorId: json['actorId'] as String,
        action: PlaybackAction.values.byName(json['action'] as String),
        trackId: json['trackId'] as String?,
        positionMs: json['positionMs'] as int?,
        isPlaying: json['isPlaying'] as bool?,
        executeAtRoomMs: json['executeAtRoomMs'] as int,
      );

  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'epoch': epoch,
    'sequence': sequence,
    'actorId': actorId,
    'action': action.name,
    if (trackId != null) 'trackId': trackId,
    if (positionMs != null) 'positionMs': positionMs,
    'executeAtRoomMs': executeAtRoomMs,
    'isPlaying': ?isPlaying,
  };
}
