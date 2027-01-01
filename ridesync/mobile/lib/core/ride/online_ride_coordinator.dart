// Keeps the server address and rider ID of one online ride together, so
// RideController does not have to repeat them in every call.

import '../models/track_info.dart';
import '../transport/online_ride_transport.dart';

/// Online lifecycle used by the ride controller. Subscribe to transport.events
/// before entry; the returned snapshot is also available to late subscribers.
class OnlineRideCoordinator {
  OnlineRideCoordinator({required this.serverUrl, required this.participantId})
    : transport = OnlineRideTransport.forRider(serverUrl, participantId);

  final Uri serverUrl;
  final String participantId;
  final OnlineRideTransport transport;

  /// Pass this method to JustAudioEngine(roomTimeMs: ...).
  int roomTimeMs() => transport.roomTimeMs();

  Future<OnlineRoomSession> createRide(
    List<TrackInfo> selectedTracks, {
    String? backupHostId,
  }) => transport.createRoom(
    serverUrl: serverUrl,
    participantId: participantId,
    queue: selectedTracks,
    backupHostId: backupHostId,
  );

  Future<OnlineRoomSession> joinRide(
    String inviteCode, {
    String? backupClaimToken,
  }) => transport.joinRoom(
    serverUrl: serverUrl,
    participantId: participantId,
    inviteCode: inviteCode,
    backupClaimToken: backupClaimToken,
  );

  Future<void> removeQueueTrack(int epoch, int sequence, String trackId) =>
      transport.removeQueueTrack(epoch, sequence, trackId);
  Future<void> endRide() => transport.endRoom();
  Future<void> leave() => transport.disconnect();
  Future<void> retryPendingLeave() =>
      transport.retryPendingLeave(serverUrl, participantId);
  Future<void> dispose() => transport.dispose();
}
