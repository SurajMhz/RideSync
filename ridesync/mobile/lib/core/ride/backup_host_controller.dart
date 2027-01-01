// Decides when the backup phone becomes host in a Bluetooth ride. RideController
// creates it and shows its message. OfflineBleTransport does the actual switch.
//
// How it works: every sign of life from the host restarts a 10-second timer.
// If the timer runs out, the backup takes over and the others look for it.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/ride_snapshot.dart';
import '../transport/offline_ble_transport.dart';
import '../transport/ride_transport.dart';

/// Applies the nearby ride's designated backup transition policy.
///
/// The transport remains authoritative for the roster signature, successor
/// identity, clock, and host epoch. This controller only decides when to ask
/// it to transition, and never promotes a backup with a stale roster.
class BackupHostController extends ChangeNotifier {
  BackupHostController({
    required OfflineBleTransport transport,
    required this.participantId,
  }) : _transport = transport {
    _eventSubscription = transport.events.listen(_handleRideEvent);
    _statusSubscription = transport.nearbyStatus.listen(_handleNearbyStatus);
  }

  static const _takeoverDelay = Duration(seconds: 10);

  final OfflineBleTransport _transport;
  final String participantId;
  late final StreamSubscription<RideEvent> _eventSubscription;
  late final StreamSubscription<NearbyStatus> _statusSubscription;

  RideSnapshot? _snapshot;
  // _silence: runs while the host is fine. _deadline: runs once the host is lost.
  Timer? _deadline, _silence;
  bool _hostLost = false;
  bool _transitioning = false;
  bool _terminal = false;
  bool _disposed = false;
  String? _message;

  bool get isDesignatedBackup => _snapshot?.backupHostId == participantId;
  bool get rosterCurrent => _transport.backupTakeoverReady;
  bool get hostLost => _hostLost;
  bool get transitioning => _transitioning;
  String? get message => _message;

  int get secondsUntilTakeover {
    if (!_hostLost) return _takeoverDelay.inSeconds;
    final remaining = _takeoverDelay.inMilliseconds - _transport.heartbeatAgeMs;
    return (remaining <= 0 ? 0 : (remaining + 999) ~/ 1000);
  }

  void _handleRideEvent(RideEvent event) {
    if (_disposed || _terminal) return;
    switch (event) {
      case RideSnapshotEvent(:final snapshot):
        _snapshot = snapshot;
        if (snapshot.hostId == participantId || _transport.hostLinkFresh) {
          _recordHostHeartbeat();
        }
        break;
      case RideTrackAvailabilityEvent(:final snapshot):
        _snapshot = snapshot;
        break;
      case RideHostChangedEvent(:final hostId):
        if (hostId == participantId) {
          _hostLost = false;
          _message = 'You are now the group host.';
          _deadline?.cancel();
        } else {
          _message = 'The designated backup is becoming group host.';
          _hostLost = true;
          _scheduleTransition();
        }
        break;
      case RideConnectionEvent(:final status):
        if (status == RideConnectionStatus.connected &&
            _transport.hostLinkFresh) {
          _recordHostHeartbeat();
        }
        break;
      case RideRoomEndedEvent(:final sessionId, :final hostId, :final epoch):
        final current = _transport.currentSnapshot;
        if (current?.sessionId == sessionId &&
            current?.epoch == epoch &&
            current?.hostId == hostId &&
            _snapshot?.sessionId == sessionId &&
            _snapshot?.epoch == epoch &&
            _snapshot?.hostId == hostId) {
          _terminal = true;
          _silence?.cancel();
          _hostLost = false;
          _deadline?.cancel();
          _deadline = null;
          _message = 'The host ended this ride.';
        }
        break;
      case RideTransferReadinessEvent():
        break;
      case RideParticipantEvent() ||
          RideCommandEvent() ||
          NearbyTrackControlEvent():
        break;
    }
    _notify();
  }

  void _handleNearbyStatus(NearbyStatus status) {
    if (_disposed || _terminal) return;
    switch (status.state) {
      case NearbyState.hostHeartbeat:
        _recordHostHeartbeat();
      case NearbyState.discovering:
        if (_hostLost && isDesignatedBackup) _scheduleTransition();
      case NearbyState.bluetoothDisabled:
      case NearbyState.parkedForegroundRecovery:
      case NearbyState.unavailable:
      case NearbyState.permissionDenied:
      case NearbyState.hostLost:
        if (_snapshot == null || _snapshot!.hostId == participantId) break;
        _silence?.cancel();
        _hostLost = true;
        if (_snapshot?.backupHostId == null) {
          _message = 'Host unavailable. Local music continues; this ride has no designated backup.';
        } else {
          _message =
              'Group host connection lost. Waiting for the 10 second handoff.';
          _scheduleTransition();
        }
        break;
      case NearbyState.backupRosterStale:
        _message = 'Backup roster is stale. Reconnect while parked before taking over.';
        break;
      case NearbyState.backupRosterCurrent:
        _message = 'Backup roster is current.';
        _scheduleTransition();
        break;
      case NearbyState.staleSuccessor:
        _message =
            'A stale host transition was rejected. Reconnect while parked.';
        break;
      default:
        break;
    }
    _notify();
  }

  void _recordHostHeartbeat() {
    if (_terminal || !_transport.hostLinkFresh) return;
    _silence?.cancel();
    if (_transport.currentSnapshot?.hostId != participantId) {
      _silence = Timer(
        _takeoverDelay - Duration(milliseconds: _transport.heartbeatAgeMs),
        () {
          if (_terminal || _disposed || _hostLost) return;
          // Do not wait for an OS disconnect callback on a silent link.
          _transport.expireSilentHost();
        },
      );
    }
    _hostLost = false;
    _deadline?.cancel();
    if (_message?.startsWith('Group host connection lost') == true ||
        _message?.startsWith('Looking for') == true ||
        _message?.startsWith('Host unavailable') == true) {
      _message = null;
    }
  }

  void _scheduleTransition() {
    _deadline?.cancel();
    if (_terminal || !_hostLost || _snapshot?.backupHostId == null) return;
    final remaining = _takeoverDelay.inMilliseconds - _transport.heartbeatAgeMs;
    if (remaining <= 0) {
      unawaited(_transitionIfReady());
      return;
    }
    _deadline = Timer(Duration(milliseconds: remaining), () {
      _deadline = null;
      unawaited(_transitionIfReady());
      _notify();
    });
  }

  Future<void> _transitionIfReady() async {
    if (_disposed ||
        _terminal ||
        _transitioning ||
        !_hostLost ||
        !_transport.canRecoverRadio ||
        _transport.hostLinkFresh ||
        secondsUntilTakeover != 0) {
      return;
    }
    final snapshot = _transport.currentSnapshot ?? _snapshot;
    final successor = snapshot?.backupHostId;
    if (snapshot == null ||
        successor == null ||
        snapshot.hostId == participantId) {
      _message = 'No designated backup is available. Local music continues.';
      _notify();
      return;
    }

    _transitioning = true;
    _notify();
    try {
      if (successor == participantId) {
        if (!_transport.backupTakeoverReady) {
          _message = 'Backup roster is stale. No host takeover was started.';
          return;
        }
        await _transport.takeOverAsDesignatedHost();
        if (_disposed || _terminal) return;
        _message = _transport.hostLinkFresh
            ? 'You are now the group host.'
            : 'Reconnecting as the group host.';
      } else {
        await _transport.followDesignatedSuccessor();
        if (_disposed || _terminal) return;
        _message = 'Looking for the original host or a verified backup.';
      }
    } on Object {
      if (_disposed || _terminal) return;
      _message = successor == participantId && !_transport.backupTakeoverReady
          ? 'Backup roster is stale. Reconnect while parked before taking over.'
          : 'Host handoff is still reconnecting. Local music continues.';
    } finally {
      _transitioning = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _silence?.cancel();
    _deadline?.cancel();
    unawaited(_eventSubscription.cancel());
    unawaited(_statusSubscription.cancel());
    super.dispose();
  }
}
