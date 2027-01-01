// What every ride connection must be able to do, and the events it reports.
// There are two: OnlineRideTransport (internet or Wi-Fi, through our server) and
// OfflineBleTransport (Bluetooth, phone to phone). RideController uses both in
// the same way, so the screens do not care which one is active.

import '../../features/ride_lobby/track_readiness.dart';
import '../models/playback_command.dart';
import '../models/ride_snapshot.dart';

class RideConnection {
  const RideConnection({
    required this.sessionId,
    required this.participantId,
    required this.mode,
    required this.inviteSecret,
    this.serverUrl,
  });

  final String sessionId;
  final String participantId;
  final RideMode mode;
  final String inviteSecret;
  final Uri? serverUrl;
}

// Everything a connection can report. "sealed" means all kinds are in this file,
// so Dart can warn us when a switch forgets one.
sealed class RideEvent {
  const RideEvent();

  /// Adapts room updates for consumers. Transports handle clock and heartbeat
  /// messages themselves.
  factory RideEvent.fromJson(Map<String, Object?> json) =>
      switch (json['type']) {
        'room_snapshot' => RideSnapshotEvent(
          RideSnapshot.fromJson(json['snapshot'] as Map<String, Object?>),
        ),
        'participant_joined' => RideParticipantEvent(
          participantId: json['participantId'] as String,
          joined: true,
        ),
        'participant_left' => RideParticipantEvent(
          participantId: json['participantId'] as String,
          joined: false,
        ),
        'command_accepted' => RideCommandEvent(
          PlaybackCommand.fromJson(json['command'] as Map<String, Object?>),
        ),
        'host_changed' => RideHostChangedEvent(
          hostId: json['hostId'] as String,
          backupHostId: json['backupHostId'] as String?,
          epoch: json['epoch'] as int,
        ),
        'room_closed' => RideConnectionEvent(
          RideConnectionStatus.roomClosed,
          sessionId: json['sessionId'] as String,
        ),
        _ => throw FormatException('Unknown ride event: ${json['type']}'),
      };
}

final class RideSnapshotEvent extends RideEvent {
  const RideSnapshotEvent(this.snapshot, {this.effectiveAtRoomMs});

  // The moment when the position in this snapshot is exactly right.
  final int? effectiveAtRoomMs;

  final RideSnapshot snapshot;
}

final class RideParticipantEvent extends RideEvent {
  const RideParticipantEvent({
    required this.participantId,
    required this.joined,
  });

  final String participantId;
  final bool joined;
}

final class RideCommandEvent extends RideEvent {
  const RideCommandEvent(this.command);

  final PlaybackCommand command;
}

final class RideHostChangedEvent extends RideEvent {
  const RideHostChangedEvent({
    required this.hostId,
    this.backupHostId,
    required this.epoch,
  });

  final String hostId;
  final String? backupHostId;
  final int epoch;
}

enum RideConnectionStatus { connecting, connected, disconnected, roomClosed }

final class RideConnectionEvent extends RideEvent {
  const RideConnectionEvent(this.status, {this.sessionId});

  final RideConnectionStatus status;
  final String? sessionId;
}

/// Authenticated nearby room termination, distinct from a lost host link.
final class RideRoomEndedEvent extends RideEvent {
  const RideRoomEndedEvent({
    required this.sessionId,
    required this.hostId,
    required this.epoch,
  });

  final String sessionId;
  final String hostId;
  final int epoch;
}

final class RideTransferReadinessEvent extends RideEvent {
  const RideTransferReadinessEvent({
    required this.participantId,
    required this.trackId,
    required this.isReady,
  });

  final String participantId;
  final String trackId;
  final bool isReady;
}

final class RideTrackAvailabilityEvent extends RideEvent {
  const RideTrackAvailabilityEvent(this.snapshot);

  final RideSnapshot snapshot;
}

/// Authenticated nearby control metadata. Audio never uses this event.
final class NearbyTrackControlEvent extends RideEvent {
  const NearbyTrackControlEvent(this.senderId, this.binding, this.message);

  final String senderId;
  final Object binding;
  final Map<String, Object?> message;
}

// "events" is a stream: a pipe that delivers events one by one as they happen.
abstract interface class RideTransport {
  Future<void> connect(RideConnection connection);
  Stream<RideEvent> get events;
  LocalTrackAvailability get availability;
  Future<void> send(PlaybackCommand command);
  Future<void> disconnect();
}
