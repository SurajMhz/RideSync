// A ride over Bluetooth, without internet. One phone is the host and does the job
// that the server does online: it decides the order of commands and keeps the
// clock. Riders only talk to the host. RideController uses this file.
// BackupHostController decides when the backup takes over, and
// native_ble_bridge.dart below it does the login.
//
// Read it in this order:
// 1. connect starts a ride as host or as rider
// 2. _receive handles every message: first the host's half, then the rider's
// 3. send, _order and _accept bring one button press to all phones
// 4. _applyTimeline in ride_controller.dart then moves the music
//
// The hardest part is the backup host. There must never be two hosts, so the host
// has a "lease": permission to host for 10 seconds, renewed by the backup again
// and again. If the backup stays silent, the host stops by itself. If the host
// stays silent for 10 seconds, the backup may take over.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../../features/ride_lobby/track_readiness.dart';
import '../models/playback_command.dart';
import '../models/ride_snapshot.dart';
import '../models/track_info.dart';
import '../ride/group_playback.dart';
import 'native_ble_bridge.dart';
import 'nearby_identity.dart';
import 'ride_transport.dart';

export 'native_ble_bridge.dart' show NearbyState, NearbyStatus;
export 'nearby_identity.dart' show NearbyInvite, NearbyIdentity;

class NearbyConnectionException implements Exception {
  const NearbyConnectionException(this.reason);
  final NearbyState reason;
  @override
  String toString() => 'Nearby ride: ${reason.name}';
}

/// Select the role before entering a nearby ride. Connect completes after
/// advertising starts (host) or after clock sync and a fresh snapshot (rider).
class OfflineBleTransport implements RideTransport {
  /// The host alone mints the invite. The returned payload can be shared as a QR
  /// or copied intact. A parked backup supplies its own public descriptor first.
  static Future<OfflineBleTransport> host({
    required String sessionId,
    required String participantId,
    required List<TrackInfo> queue,
    NearbyIdentity? backup,
  }) async => OfflineBleTransport._(
    await NearbyInvite.create(sessionId, participantId, backup: backup),
    true,
    queue,
  );

  factory OfflineBleTransport.rider({
    required String invitePayload,
    NearbyIdentity? confirmedBackup,
  }) {
    final invite = NearbyInvite.parse(invitePayload);
    if (confirmedBackup != null
        ? invite.backup?.matches(confirmedBackup) != true
        : invite.backup != null) {
      throw const FormatException(
        'Confirm the backup key with the backup phone',
      );
    }
    return OfflineBleTransport._(invite, false, const []);
  }

  OfflineBleTransport._(this.invite, this._initialHost, List<TrackInfo> queue)
    : _host = _initialHost,
      _queue = List.unmodifiable(queue);

  final NearbyInvite invite;
  bool _host;
  final bool _initialHost;
  bool _hostInviteUsed = false;
  final List<TrackInfo> _queue;
  String? get backupHostId => invite.backup?.actor;
  final _events = StreamController<RideEvent>.broadcast();
  final _statuses = StreamController<NearbyStatus>.broadcast();
  final _availability = LocalTrackAvailability();
  final _clock = Stopwatch();
  final _readyPeers = <String>{};
  final _requests = <int, Completer<void>>{};
  final _samples = <({int rtt, int offset})>[];
  NativeBleBridge? _bridge;
  RideSnapshot? _state;
  Completer<void>? _entry;
  String? _hostId;
  // _offset: the difference between the host's clock and ours.
  // _anchor: the moment when the position in _state is exactly right.
  int _offset = 0, _anchor = 0, _requestId = 0;
  final _probes = <int>{};
  bool _connected = false, _entered = false, _synced = false;
  bool _roomEnded = false;
  bool _backupSnapshotReady = false;
  int? _backupSequence;
  String? _activationId, _preparedId;
  ({String id, RideSnapshot state, int at, bool queueChange})? _pendingRecord;
  ({
    String id,
    int next,
    int roster,
    Object link,
    Completer<void> ready,
    Completer<void> recorded,
  })?
  _replication;
  Timer? _recoveryWindow;
  Future<void>? _releaseOperation;
  Timer? _heartbeat, _retry, _primaryLease;
  int? _leaseAt;
  ({String id, int sent, int roster, int sequence, int revision, Object link})?
  _proposal;
  String? _acknowledgedProposal;
  int? _receivedRevision, _confirmedSequence, _confirmedRoster;
  Object? _confirmedLink, _releasedLink, _activeGrantLink;
  int? _activeGrantRoster;
  bool _releasing = false, _radioPaused = false;
  int? _lastVerifiedHost;
  String? _releaseId;
  Completer<void>? _releaseReceipt;
  int get heartbeatAgeMs => _lastVerifiedHost == null
      ? 0
      : _clock.elapsedMilliseconds - _lastVerifiedHost!;
  int? _probeSentAt;
  bool get canRecoverRadio => !_radioPaused;
  bool get hostLinkFresh =>
      _connected &&
      (_host ||
          (_lastVerifiedHost != null &&
              _clock.elapsedMilliseconds - _lastVerifiedHost! < 10000));
  String? departureWarning;
  String? _endId;
  final _endPeers = <String>{};
  final _endReceipts = <String>{};
  Completer<void>? _endWait;
  bool get ending => _endId != null;
  bool get retiredPrimary => _initialHost && !_host;
  bool get awaitingBackup => _host && _leaseAt != null && !hasConfirmedBackup;
  bool get _leaseExpired =>
      _leaseAt != null && _clock.elapsedMilliseconds - _leaseAt! >= 10000;
  final _snapshotRevision = <String, int>{};
  int? _predecessorSequence;
  bool _staleAuthority = false;
  bool _announceHostChange = false;
  int? _candidateOffset;
  int _authorityGeneration = 0;
  Future<void> _ordering = Future.value();
  final _barriers = <String, Completer<void>>{};
  int _barrierId = 0;
  int _queuedControls = 0;

  @override
  Stream<RideEvent> get events => _events.stream;

  @override
  LocalTrackAvailability get availability => _availability;
  Stream<NearbyStatus> get nearbyStatus => _statuses.stream;
  // The host's clock is the ride's shared clock.
  int roomTimeMs() => _clock.elapsedMilliseconds + _offset;
  RideSnapshot? get currentSnapshot =>
      _state == null ? null : _project(roomTimeMs());
  int get snapshotEffectiveAtRoomMs => _anchor;
  bool get hasConfirmedBackup =>
      _leaseAt != null &&
      _confirmedSequence == _state?.sequence &&
      _confirmedRoster != null &&
      _confirmedRoster == _bridge?.sealedRoster &&
      _confirmedRoster == _activeGrantRoster &&
      identical(_activeGrantLink, _confirmedLink) &&
      identical(_confirmedLink, _bridge?.bindingFor(backupHostId!)) &&
      _readyPeers.contains(backupHostId) &&
      !_leaseExpired;
  bool get backupTakeoverReady =>
      !_releasing &&
      // A pending record does not block takeover: promotion starts from it.
      _backupSequence == _state?.sequence &&
      _backupSnapshotReady &&
      _bridge?.backupRosterCurrent == true;
  String? get participantId => _bridge?.connection.participantId;
  int get trackTransferGeneration => _authorityGeneration;

  /// In the centered BLE topology, a rider has an authenticated link only
  /// to the current host. Track negotiation is never relayed.
  Object? trackPeerBinding(String peer) {
    if (!_connected ||
        _roomEnded ||
        ending ||
        _staleAuthority ||
        !_state!.participantIds.contains(peer) ||
        !(_host ? _readyPeers.contains(peer) : peer == _hostId)) {
      return null;
    }
    return _bridge?.bindingFor(peer);
  }

  Future<void> sendTrackControl(
    String recipient,
    Map<String, Object?> message,
  ) async {
    if (trackPeerBinding(recipient) == null ||
        !_validTransferMetadata(message)) {
      throw StateError('File sharing requires a direct nearby ride link');
    }
    await _bridge!.send(recipient, {'t': 'trackControl', 'body': message});
  }

  void setTrackTransferStatus(
    String recipient,
    String hash,
    TrackTransferStatus? status, {
    required int generation,
  }) {
    if (!_connected ||
        _roomEnded ||
        !_host ||
        _staleAuthority ||
        generation != _authorityGeneration) {
      return;
    }
    final state = _state!;
    if (!state.participantIds.contains(recipient)) return;
    final stages = {...?state.trackTransfers[recipient]};
    var changed = false;
    for (final (index, track) in state.queue.indexed) {
      if (track.sha256 != hash || stages[index] == status) continue;
      changed = true;
      if (status == null) {
        stages.remove(index);
      } else {
        stages[index] = status;
      }
    }
    if (!changed) return;
    final all = {...state.trackTransfers};
    if (stages.isEmpty) {
      all.remove(recipient);
    } else {
      all[recipient] = stages;
    }
    _state = _copy(state, transfers: all);
    _publishTrackAvailability();
  }

  bool _validTransferMetadata(Object? value) =>
      value is BleJson && utf8.encode(jsonEncode(value)).length <= 2048;

  @override
  Future<void> connect(RideConnection connection) async {
    if (_bridge != null) throw StateError('A ride is already active');
    if (_hostInviteUsed) {
      throw StateError('Create a new invite to start another nearby ride');
    }
    _host = _initialHost;
    if (connection is! NearbyRideConnection ||
        !identical(connection.invite, invite) ||
        (_host && connection.participantId != invite.primary.actor) ||
        (!_host && connection.participantId == invite.primary.actor)) {
      throw ArgumentError('Use the connection from this ride invitation');
    }
    if (_host) {
      if (_queue.any(
            (t) =>
                !validNearbyId(t.id) ||
                t.durationMs <= 0 ||
                !_hashPattern.hasMatch(t.sha256),
          ) ||
          _queue.map((t) => t.id).toSet().length != _queue.length ||
          utf8
                  .encode(jsonEncode(_queue.map((t) => t.toJson()).toList()))
                  .length >
              8192) {
        throw ArgumentError(
          'Nearby queue metadata must fit in 8 KiB with unique tracks',
        );
      }
      _state = RideSnapshot(
        sessionId: connection.sessionId,
        mode: RideMode.nearby,
        hostId: connection.participantId,
        backupHostId: backupHostId,
        epoch: 1,
        sequence: 0,
        queue: _queue,
        currentTrackId: _queue.firstOrNull?.id,
        positionMs: 0,
        isPlaying: false,
        participantIds: [connection.participantId],
      );
    } else {
      _state = null;
    }
    _clock
      ..reset()
      ..start();
    _anchor = _offset = 0;
    _entered = _connected = _synced = false;
    _roomEnded = false;
    _leaseAt = null;
    _proposal = null;
    _activationId = _preparedId = null;
    _pendingRecord = null;
    _replication = null;
    _backupSequence = null;
    _releaseOperation = null;
    _confirmedLink = _releasedLink = _activeGrantLink = null;
    _activeGrantRoster = null;
    _confirmedSequence = _confirmedRoster = _receivedRevision = null;
    _acknowledgedProposal = null;
    _lastVerifiedHost = _probeSentAt = null;
    _releasing = _radioPaused = false;
    departureWarning = null;
    _endId = null;
    _endPeers.clear();
    _endReceipts.clear();
    _backupSnapshotReady = false;
    _samples.clear();
    _staleAuthority = false;
    _announceHostChange = false;
    _candidateOffset = null;
    _predecessorSequence = null;
    _snapshotRevision.clear();
    final b = _bridge = NativeBleBridge(connection, host: _host);
    final done = _entry = Completer<void>();
    // A terminal entry error can precede teardown of this bridge.
    bool acceptsEvents() => _bridge == b && (_entered || !done.isCompleted);
    b.onStatus = (s) {
      if (acceptsEvents()) _onStatus(s);
    };
    b.onMessage = (actor, m) {
      if (acceptsEvents()) _receive(actor, m);
    };
    b.onRosterSealed = (actor) {
      if (acceptsEvents() && _host && _readyPeers.contains(actor)) {
        _offerDelegation(actor);
      }
    };
    _connection(RideConnectionStatus.connecting);
    try {
      await Future.wait<void>([
        b.start(),
        done.future.timeout(
          const Duration(seconds: 60),
          onTimeout: () => throw const NearbyConnectionException(
            NearbyState.discoveryTimeout,
          ),
        ),
      ], eagerError: true);
      if (_bridge != b) throw StateError('Nearby entry cancelled');
    } catch (_) {
      if (_bridge == b) await disconnect();
      rethrow;
    } finally {
      if (_entry == done) _entry = null;
    }
  }

  void _connection(RideConnectionStatus status) => _events.add(
    RideConnectionEvent(status, sessionId: _bridge?.connection.sessionId),
  );

  void _online() {
    if (_connected) return;
    _retry?.cancel();
    _entered = _connected = true;
    _connection(RideConnectionStatus.connected);
    _observeAvailableTracks();
    if (_entry?.isCompleted == false) _entry!.complete();
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_host) {
        if (_leaseExpired && !ending) {
          unawaited(_retirePrimary());
          return;
        }
        for (final actor in _bridge!.actors) {
          _post(actor, {
            't': 'beat',
            'epoch': _state!.epoch,
            'sequence': _state!.sequence,
          });
        }
      } else if (hostLinkFresh) {
        _probe();
      } else {
        expireSilentHost();
      }
    });
  }

  void _onStatus(NearbyStatus status) {
    if (_roomEnded) return;
    if (_staleAuthority && status.state == NearbyState.hostLost) return;
    if (status.state == NearbyState.staleSuccessor) {
      _staleAuthority =
          _bridge?.authorityEpoch != 1 &&
          !(retiredPrimary && _state?.epoch == 1);
    }
    if (status.state == NearbyState.bluetoothDisabled ||
        status.state == NearbyState.parkedForegroundRecovery ||
        status.state == NearbyState.permissionDenied) {
      _radioPaused = true;
    }
    if (_radioPaused) {
      _recoveryWindow?.cancel();
      _recoveryWindow = null;
    }
    _statuses.add(status);
    if (_bridge?.recoveryAdvertiser == true &&
        (status.state == NearbyState.peerConnected ||
            status.state == NearbyState.advertising ||
            status.state == NearbyState.peerLost)) {
      return;
    }
    final id = status.peerId;
    switch (status.state) {
      case NearbyState.radioRestored:
        if (_entered && !_connected) unawaited(retryDiscovery());
      case NearbyState.advertising:
        if (!_host) return;
        if (_leaseExpired && !ending) {
          unawaited(_retirePrimary());
          return;
        }
        if (_initialHost && backupHostId != null) _hostInviteUsed = true;
        if (_announceHostChange) {
          _announceHostChange = false;
          _events.add(
            RideHostChangedEvent(hostId: _state!.hostId, epoch: _state!.epoch),
          );
        }
        _online();
        _emitSnapshot();
      case NearbyState.peerConnected:
        if (_host) {
          _members(id!, true);
          if (ending) _endPeers.add(id);
        } else {
          _hostId = id;
          _preparedId = null;
          _probes.clear();
          _receivedRevision = null;
          _acknowledgedProposal = null;
          _synced = false;
          _samples.clear();
          _probeSentAt = null;
          _probe();
        }
      case NearbyState.peerLost:
        if (_host && id != null) {
          if (id == backupHostId) _proposal = null;
          _endBarrier(id);
          _readyPeers.remove(id);
          _snapshotRevision.remove(id);
          _members(id, false);
        }
      case NearbyState.hostLost:
      case NearbyState.discoveryTimeout:
      case NearbyState.connectionFailed:
      case NearbyState.unavailable:
      case NearbyState.bluetoothDisabled:
      case NearbyState.permissionDenied:
      case NearbyState.parkedForegroundRecovery:
      case NearbyState.staleSuccessor:
        if (_bridge?.isDesignatedBackup == true && !backupTakeoverReady) {
          _statuses.add(const NearbyStatus(NearbyState.backupRosterStale));
        }
        if (_connected) ++_authorityGeneration;
        _connected = _synced = false;
        _availability.reset();
        _probes.clear();
        _heartbeat?.cancel();
        _retry?.cancel();
        _failRequests();
        _clearTrackTransfers();
        _connection(RideConnectionStatus.disconnected);
        if (!_entered && _entry?.isCompleted == false) {
          _entry!.completeError(NearbyConnectionException(status.state));
        } else if (!_host &&
            _entered &&
            !_radioPaused &&
            !status.recovering &&
            status.state != NearbyState.permissionDenied &&
            status.state != NearbyState.parkedForegroundRecovery &&
            status.state != NearbyState.staleSuccessor &&
            !_staleAuthority &&
            status.state != NearbyState.bluetoothDisabled) {
          _retry?.cancel();
          _retry = Timer(
            const Duration(seconds: 2),
            () => unawaited(retryDiscovery()),
          );
        }
      case NearbyState.authenticationFailed:
      case NearbyState.enrollmentWaitingForBackup:
        if (!_host && _entry?.isCompleted == false) {
          _entry!.completeError(NearbyConnectionException(status.state));
        }
      case NearbyState.discovering:
      case NearbyState.peerFound:
      case NearbyState.hostHeartbeat:
      case NearbyState.backupRosterCurrent:
      case NearbyState.backupRosterStale:
        break;
    }
  }

  /// Retry after restoring Bluetooth or changing a denied permission.
  Future<void> retryDiscovery() async {
    final b = _bridge;
    if (b == null ||
        !_entered ||
        _connected ||
        _staleAuthority ||
        _roomEnded ||
        _releasing) {
      // A stale signed successor requires a fresh invite.
      return;
    }
    _retry?.cancel();
    _radioPaused = false;
    if (retiredPrimary && _state?.epoch == 1) {
      if (_recoveryWindow == null) {
        await _retirementWindow(advertise: true);
      }
      return;
    } else if (!_host && _state != null) {
      b.prepareRecovery(_state!.sequence);
    }
    if (_host && _leaseExpired && !ending) {
      await _retirePrimary();
      return;
    }
    _connection(RideConnectionStatus.connecting);
    try {
      await b.start();
    } on Object {
      if (b == _bridge) _onStatus(const NearbyStatus(NearbyState.unavailable));
    }
  }

  // Bound every grant to the primary's send time, including its round trip.
  // The backup answered, so the host may go on for 10 seconds from the moment the
  // question was sent.
  void _renewLease(int sent) {
    final now = _clock.elapsedMilliseconds;
    if (now - sent >= 10000 || _leaseExpired || sent < (_leaseAt ?? 0)) return;
    _leaseAt = sent;
    _primaryLease?.cancel();
    _primaryLease = Timer(
      Duration(milliseconds: 10000 - (now - _leaseAt!)),
      () {
        unawaited(_retirePrimary());
      },
    );
  }

  Future<void> _retirePrimary() async {
    if (!_initialHost ||
        !_host ||
        !_entered ||
        _roomEnded ||
        ending ||
        !_leaseExpired ||
        _bridge == null) {
      return;
    }
    try {
      await followDesignatedSuccessor();
    } on Object {
      if (_bridge != null) {
        _onStatus(const NearbyStatus(NearbyState.unavailable));
      }
    }
  }

  Future<void> _retirementWindow({required bool advertise}) async {
    final b = _bridge;
    if (b == null ||
        !retiredPrimary ||
        _state?.epoch != 1 ||
        _roomEnded ||
        _radioPaused) {
      return;
    }
    _recoveryWindow?.cancel();
    b.configureRetiredPrimary(_state!.sequence, advertise: advertise);
    _recoveryWindow = Timer(Duration(seconds: advertise ? 35 : 45), () {
      unawaited(_retirementWindow(advertise: !advertise));
    });
    try {
      await b.start();
    } on Object {
      if (_bridge == b) _onStatus(const NearbyStatus(NearbyState.unavailable));
    }
  }

  /// Called by the heartbeat deadline even if the OS has not reported a
  /// broken link. A stale roster must recover from the primary first.
  void expireSilentHost() {
    if (_host || !_entered || _roomEnded || _releasing) return;
    _onStatus(const NearbyStatus(NearbyState.hostLost));
  }

  /// Called by BackupHostController once it decides to switch. The clock and
  /// playback state stay in the existing transport throughout a role change.
  Future<void> followDesignatedSuccessor() => _switchAuthority(promote: false);
  Future<void> takeOverAsDesignatedHost() => _switchAuthority(promote: true);

  Future<void> _switchAuthority({required bool promote}) async {
    final b = _bridge;
    final old = _state;
    final next = old?.backupHostId;
    if (!_entered ||
        _releasing ||
        _roomEnded ||
        b == null ||
        old == null ||
        next == null ||
        next != invite.backup?.actor ||
        b.authorityEpoch != old.epoch ||
        (b.connection.participantId == next) != promote) {
      throw StateError('No authenticated backup delegation for this role');
    }
    if (promote &&
        (_connected ||
            _radioPaused ||
            _lastVerifiedHost == null ||
            heartbeatAgeMs < 10000)) {
      throw StateError('Wait for authenticated host loss before taking over.');
    }
    if (_host && !promote && !_leaseExpired) {
      throw StateError('Primary authority remains active.');
    }
    if (promote && !backupTakeoverReady) {
      const status = NearbyStatus(NearbyState.backupRosterStale);
      _statuses.add(status);
      throw NearbyConnectionException(status.state);
    }
    // An unresolved record N+1 is either published or about to be aborted;
    // the decision is lost with the primary. Promoting from N+1 is safe in
    // both cases: riders accept any successor based on a sequence at or above
    // their own, and the retired primary's floor is N or N+1. An aborted
    // control may therefore take effect at takeover. Nothing changes until
    // the bridge accepts the transition, so a refused promotion leaves the
    // record pending for the primary's decision.
    final pending = promote ? _pendingRecord : null;
    final adopt = pending != null && pending.state.sequence == old.sequence + 1;
    final base = adopt ? pending.state : old;
    b.selectSuccessor(base.sequence, promote: promote);
    if (adopt) {
      _state = base;
      _anchor = pending.at;
      _backupSequence = base.sequence;
    }
    if (promote) _pendingRecord = null;
    ++_authorityGeneration;
    _retry?.cancel();
    _heartbeat?.cancel();
    _primaryLease?.cancel();
    _leaseAt = null;
    _availability.reset();
    _failRequests();
    _readyPeers.clear();
    _snapshotRevision.clear();
    _probes.clear();
    _connected = _synced = false;
    _host = promote;
    _hostId = next;
    if (promote) {
      final at = math.max(roomTimeMs(), _anchor);
      final s = _project(at);
      _predecessorSequence = base.sequence;
      _state = RideSnapshot(
        sessionId: s.sessionId,
        mode: s.mode,
        hostId: next,
        epoch: base.epoch + 1,
        sequence: base.sequence + 1,
        queue: s.queue,
        currentTrackId: s.currentTrackId,
        positionMs: s.positionMs,
        isPlaying: s.isPlaying,
        participantIds: [next],
        trackTransfers: const {},
      );
      _anchor = at;
      _announceHostChange = true;
    } else {
      // Keep the cached timeline during discovery. Transfer state belongs to
      // the retired authority and must not survive into that cached view.
      _state = _copy(old, transfers: const {});
    }
    if (old.trackTransfers.isNotEmpty) {
      _events.add(RideTrackAvailabilityEvent(_state!));
    }
    _connection(RideConnectionStatus.connecting);
    if (retiredPrimary) {
      // A confirmed backup normally promotes without any reconciliation.
      // If the first grant may be missing, offer the frozen checkpoint first.
      await _retirementWindow(advertise: _activeGrantLink == null);
    } else {
      await b.start();
    }
  }

  void _post(String actor, BleJson m) {
    // The bridge closes the same ordered link on a native queue failure.
    unawaited(_bridge!.send(actor, m).catchError((Object _) {}));
  }

  void _members(String actor, bool joined) {
    final previous = _state!;
    final members = [previous.hostId, ..._bridge!.actors];
    _state = _copy(
      previous,
      members: members,
      ready: {
        for (final id in members)
          if (id != actor) id: previous.readyTrackIndexes[id] ?? const <int>{},
      },
      transfers: {
        for (final entry in previous.trackTransfers.entries)
          if (entry.key != actor && members.contains(entry.key))
            entry.key: entry.value,
      },
    );
    _events.add(RideParticipantEvent(participantId: actor, joined: joined));
    for (final peer in _readyPeers) {
      _post(peer, {'t': 'members', 'ids': _state!.participantIds});
    }
    _publishTrackAvailability();
  }

  void reconcileForeground() {
    if (!_host && _connected && !hostLinkFresh) expireSilentHost();
    if (_host && _leaseExpired && !ending) unawaited(_retirePrimary());
  }

  void _verifiedHeartbeat(String actor) {
    _lastVerifiedHost = _clock.elapsedMilliseconds;
    _statuses.add(NearbyStatus(NearbyState.hostHeartbeat, actor));
  }

  // Offer, ack, grant, active: four small messages that make sure the backup has the
  // newest riders and song position before it may ever take over.
  void _offerDelegation(String actor) {
    final b = _bridge!;
    final link = b.bindingFor(actor);
    final roster = b.sealedRoster;
    final revision = _snapshotRevision[actor];
    if (!_initialHost ||
        actor != backupHostId ||
        ending ||
        _leaseExpired ||
        link == null ||
        identical(link, _releasedLink) ||
        roster == null ||
        revision == null) {
      return;
    }
    final state = _state!;
    final id = nearbyNonce();
    _proposal = (
      id: id,
      sent: _clock.elapsedMilliseconds,
      roster: roster,
      sequence: state.sequence,
      revision: revision,
      link: link,
    );
    _post(actor, {
      't': 'delegationOffer',
      'id': id,
      'sessionId': state.sessionId,
      'epoch': state.epoch,
      'sequence': state.sequence,
      'revision': revision,
      'roster': roster,
    });
  }

  void _acceptDelegationAck(String actor, BleJson m) {
    final p = _proposal;
    final b = _bridge!;
    if (actor != backupHostId ||
        !_initialHost ||
        ending ||
        p == null ||
        !identical(p.link, b.bindingFor(actor)) ||
        identical(p.link, _releasedLink) ||
        m['id'] != p.id ||
        m['sessionId'] != invite.sessionId ||
        m['epoch'] != 1 ||
        m['sequence'] != p.sequence ||
        m['roster'] != p.roster ||
        m['revision'] != p.revision ||
        // Membership, readiness and transfer updates replace the snapshot
        // without changing the timeline the backup would promote from. An
        // identity check would drop renewals and retire a healthy primary.
        _state?.epoch != 1 ||
        _state?.sequence != p.sequence ||
        b.sealedRoster != p.roster ||
        _snapshotRevision[actor] != p.revision ||
        _leaseExpired ||
        _clock.elapsedMilliseconds - p.sent >= 10000) {
      return;
    }
    _proposal = null;
    _confirmedLink = p.link;
    _activationId = p.id;
    _confirmedSequence = p.sequence;
    _confirmedRoster = p.roster;
    b.setDelegationActive(true);
    _renewLease(p.sent);
    _post(actor, {...m, 't': 'delegationGrant'});
    _events.add(RideTrackAvailabilityEvent(_state!));
  }

  void _acceptBackupRelease(String actor, BleJson m) {
    final b = _bridge!;
    if (!_initialHost ||
        actor != backupHostId ||
        ending ||
        _leaseExpired ||
        b.bindingFor(actor) == null ||
        m['sessionId'] != invite.sessionId ||
        m['epoch'] != _state!.epoch ||
        m['id'] is! String) {
      return;
    }
    // The pinned backup irrevocably disarms its own promotion before sending.
    _releasedLink = b.bindingFor(actor);
    _proposal = null;
    _activationId = null;
    _confirmedLink = _activeGrantLink = null;
    _activeGrantRoster = null;
    _confirmedSequence = _confirmedRoster = null;
    _primaryLease?.cancel();
    _leaseAt = null;
    b.setDelegationActive(false);
    _post(actor, {...m, 't': 'backupReleased'});
    _events.add(RideTrackAvailabilityEvent(_state!));
  }

  // Rider to host: "what time is it?" The "pong" answer also proves it is alive.
  void _probe() {
    final now = _clock.elapsedMilliseconds;
    _probes.removeWhere((t) => now - t >= 10000);
    _probes.add(now);
    _post(_hostId!, {
      't': 'probe',
      'c': now,
      'sync': !_synced,
      'pending': _pendingRecord?.id,
    });
  }

  // m['t'] is the type of the message.
  void _receive(String actor, BleJson m) {
    if (_staleAuthority || _roomEnded) return;
    if (_bridge!.recoveryAdvertiser) {
      if (actor == backupHostId &&
          retiredPrimary &&
          _state?.epoch == 1 &&
          _confirmedRoster != null &&
          m['t'] == 'probe') {
        _post(actor, {
          't': 'retiredCheckpoint',
          's': _state!.toJson(),
          'at': _anchor,
          'roster': _confirmedRoster,
          'c': m['c'],
          'h': roomTimeMs(),
        });
      } else if (actor == backupHostId &&
          m['t'] == 'checkpointAccepted' &&
          m['sessionId'] == invite.sessionId &&
          m['epoch'] == 1 &&
          m['sequence'] == _state?.sequence) {
        unawaited(_retirementWindow(advertise: false));
      }
      return;
    }
    if (_host) {
      if (_leaseExpired && !ending) {
        unawaited(_retirePrimary());
        return;
      }
      switch (m['t']) {
        case 'endAck':
          if (_endId != null &&
              m['id'] == _endId &&
              m['sessionId'] == _state!.sessionId &&
              m['epoch'] == _state!.epoch &&
              _endPeers.contains(actor)) {
            _endReceipts.add(actor);
            if (_endReceipts.containsAll(_endPeers) &&
                _endWait?.isCompleted == false) {
              _endWait!.complete();
            }
          }
        case 'trackControl':
          _receiveTrackControl(actor, m);
        case 'trackHashes':
          final hashes = m['hashes'];
          if (_readyPeers.contains(actor) &&
              m['epoch'] == _state!.epoch &&
              hashes is List &&
              hashes.length <= _state!.queue.length &&
              hashes.every(
                (hash) => hash is String && _hashPattern.hasMatch(hash),
              )) {
            if (!_setAvailableTracks(actor, hashes.cast<String>().toSet())) {
              _sendTrackAvailability(actor);
            }
          }
        case 'delegationActive':
          if (actor == backupHostId &&
              identical(_confirmedLink, _bridge!.bindingFor(actor)) &&
              m['id'] == _activationId &&
              m['sessionId'] == invite.sessionId &&
              m['epoch'] == 1 &&
              m['sequence'] == _confirmedSequence &&
              m['roster'] == _confirmedRoster &&
              _confirmedRoster != null) {
            _activeGrantLink = _confirmedLink;
            _activeGrantRoster = _confirmedRoster;
            _bridge!.admitReplicatedRoster(_confirmedRoster!);
            _events.add(RideTrackAvailabilityEvent(_state!));
          }
        case 'replicaReady':
        case 'replicaRecorded':
          final p = _replication;
          if (p != null &&
              actor == backupHostId &&
              identical(p.link, _bridge!.bindingFor(actor)) &&
              m['id'] == p.id &&
              m['sessionId'] == invite.sessionId &&
              m['epoch'] == 1 &&
              m['sequence'] == p.next &&
              m['roster'] == p.roster) {
            final ack = m['t'] == 'replicaReady' ? p.ready : p.recorded;
            if (!ack.isCompleted) ack.complete();
          }
        case 'delegationAck':
          _acceptDelegationAck(actor, m);
        case 'releaseBackup':
          _acceptBackupRelease(actor, m);
        case 'probe':
          _post(actor, {
            't': 'pong',
            'c': m['c'] as int,
            'h': roomTimeMs(),
            'epoch': _state!.epoch,
            'sequence': _state!.sequence,
          });
          final firstProbe = _readyPeers.add(actor);
          if (m['sync'] == true || firstProbe) {
            _sendSnapshot(actor);
          }
          if (firstProbe) {
            _publishTrackAvailability();
            if (ending) _sendEnd(actor);
          }
          if (actor == backupHostId &&
              m['pending'] is String &&
              m['pending'] != _replication?.id) {
            _post(actor, {
              't': 'replicaDecision',
              'id': m['pending'],
              'sessionId': invite.sessionId,
              'epoch': 1,
              'sequence': _state!.sequence,
            });
          }
          _offerDelegation(actor);
        case 'sync':
          _sendSnapshot(actor);
        case 'barrierAck':
          if (m['id'] == _barrierId) _endBarrier(actor);
        case 'request':
          if (!_readyPeers.contains(actor)) return;
          final request = m['r'] as int;
          final cmd = PlaybackCommand.fromJson(m['cmd'] as BleJson);
          final generation = _authorityGeneration;
          final binding = _bridge!.bindingFor(actor);
          bool sameRequester() =>
              generation == _authorityGeneration &&
              _readyPeers.contains(actor) &&
              identical(binding, _bridge?.bindingFor(actor));
          unawaited(
            _order(actor, cmd).then(
              (_) {
                if (sameRequester()) {
                  _post(actor, {'t': 'result', 'r': request, 'ok': true});
                }
              },
              onError: (Object _) {
                if (sameRequester()) {
                  _post(actor, {'t': 'result', 'r': request, 'ok': false});
                  _sendSnapshot(actor);
                }
              },
            ),
          );
      }
      return;
    }
    if (actor != _hostId ||
        (_releasing &&
            m['t'] != 'backupReleased' &&
            m['t'] != 'trackControl')) {
      return;
    }
    if (_connected && !hostLinkFresh && !_releasing) {
      expireSilentHost();
      return;
    }
    bool matchesTimeline() =>
        m['epoch'] == _state?.epoch && m['sequence'] == _state?.sequence;
    switch (m['t']) {
      case 'replicaPrepare':
      case 'replicaRecord':
        final state = _state;
        final b = _bridge!;
        if (!b.isDesignatedBackup ||
            !_connected ||
            !_synced ||
            !_backupSnapshotReady ||
            state == null ||
            actor != invite.primary.actor ||
            m['sessionId'] != invite.sessionId ||
            m['epoch'] != 1 ||
            !validNearbyKey(m['id']) ||
            b.committedRoster == null ||
            m['roster'] != b.committedRoster ||
            m['sequence'] != state.sequence + 1 ||
            _backupSequence != state.sequence ||
            _pendingRecord != null) {
          return;
        }
        if (m['t'] == 'replicaPrepare') {
          _preparedId = m['id'] as String;
        } else {
          if (m['id'] != _preparedId) return;
          final at = m['at'] as int;
          final queueChange = m.containsKey('s');
          final next = queueChange
              ? RideSnapshot.fromJson(m['s'] as BleJson)
              : state.withPlayback(
                  nextSequence: state.sequence + 1,
                  trackId: m['track'] as String,
                  position: m['position'] as int,
                  playing: m['playing'] as bool,
                );
          final current = next.currentTrack;
          if (next.sessionId != state.sessionId ||
              next.epoch != state.epoch ||
              next.hostId != actor ||
              next.backupHostId != participantId ||
              next.mode != RideMode.nearby ||
              next.sequence != m['sequence'] ||
              next.queue.any((t) => t.durationMs <= 0) ||
              !next.participantIds.contains(participantId) ||
              current == null ||
              next.positionMs < 0 ||
              next.positionMs > current.durationMs ||
              at < 0) {
            return;
          }
          _pendingRecord = (
            id: _preparedId!,
            state: next,
            at: at,
            queueChange: queueChange,
          );
          _preparedId = null;
        }
        _post(actor, {
          't': m['t'] == 'replicaPrepare' ? 'replicaReady' : 'replicaRecorded',
          'id': m['id'],
          'sessionId': invite.sessionId,
          'epoch': 1,
          'sequence': state.sequence + 1,
          'roster': m['roster'],
        });
      case 'replicaDecision':
        final p = _pendingRecord;
        if (p == null ||
            !_connected ||
            !_synced ||
            !_bridge!.isDesignatedBackup ||
            actor != invite.primary.actor ||
            m['sessionId'] != invite.sessionId ||
            m['epoch'] != 1 ||
            m['id'] != p.id) {
          return;
        }
        if (m['sequence'] == p.state.sequence) {
          if (_state!.sequence == p.state.sequence - 1) {
            if (p.queueChange) ++_authorityGeneration;
            _state = p.state;
            _anchor = p.at;
            _backupSequence = p.state.sequence;
            _verifiedHeartbeat(actor);
            _emitSnapshot();
            _observeAvailableTracks();
          }
          _pendingRecord = null;
        } else if (m['sequence'] == p.state.sequence - 1) {
          _pendingRecord = null;
        }
      case 'retiredCheckpoint':
        final c = m['c'];
        if (_releasing ||
            !_bridge!.isDesignatedBackup ||
            actor != invite.primary.actor ||
            c is! int ||
            !_probes.remove(c) ||
            _clock.elapsedMilliseconds - c >= 10000 ||
            m['roster'] is! int ||
            m['at'] is! int ||
            m['h'] is! int) {
          return;
        }
        final frozen = RideSnapshot.fromJson(m['s'] as BleJson);
        if (frozen.sessionId != invite.sessionId ||
            frozen.epoch != 1 ||
            frozen.mode != RideMode.nearby ||
            frozen.hostId != actor ||
            frozen.backupHostId != participantId ||
            frozen.sequence < (_state?.sequence ?? 0) ||
            frozen.queue.any((t) => t.durationMs <= 0) ||
            !_bridge!.commitBackupRoster(m['roster'] as int)) {
          return;
        }
        _pendingRecord = null;
        _state = frozen;
        _anchor = m['at'] as int;
        _offset = (m['h'] as int) - (c + _clock.elapsedMilliseconds) ~/ 2;
        _backupSnapshotReady = true;
        _backupSequence = frozen.sequence;
        _post(actor, {
          't': 'checkpointAccepted',
          'sessionId': invite.sessionId,
          'epoch': 1,
          'sequence': frozen.sequence,
        });
        expireSilentHost();
      case 'backupReleased':
        if (_releasing &&
            m['id'] == _releaseId &&
            actor == invite.primary.actor &&
            m['sessionId'] == invite.sessionId &&
            m['epoch'] == 1 &&
            _releaseReceipt?.isCompleted == false) {
          _releaseReceipt!.complete();
        }
      case 'delegationOffer':
      case 'delegationGrant':
        if (_releasing ||
            !_connected ||
            !_synced ||
            !_bridge!.isDesignatedBackup ||
            actor != invite.primary.actor ||
            m['id'] is! String ||
            m['sessionId'] != _state!.sessionId ||
            m['epoch'] != _state!.epoch ||
            m['sequence'] != _state!.sequence ||
            m['revision'] != _receivedRevision ||
            m['roster'] == null ||
            m['roster'] != _bridge!.sealedRoster) {
          return;
        }
        if (m['t'] == 'delegationOffer') {
          _acknowledgedProposal = m['id'] as String;
          _post(actor, {...m, 't': 'delegationAck'});
        } else if (_acknowledgedProposal == m['id']) {
          if (!_bridge!.commitBackupRoster(m['roster'] as int)) return;
          _backupSnapshotReady = true;
          _backupSequence = _state!.sequence;
          _post(actor, {...m, 't': 'delegationActive'});
          _verifiedHeartbeat(actor);
          _statuses.add(const NearbyStatus(NearbyState.backupRosterCurrent));
        }
      case 'endRoom':
        _acceptRoomEnd(actor, m);
      case 'trackControl':
        _receiveTrackControl(actor, m);
      case 'trackAvailability':
        if (!_connected ||
            m['epoch'] != _state!.epoch ||
            m['epoch'] != _bridge!.authorityEpoch) {
          return;
        }
        final ready = <String, Set<int>>{};
        for (final entry in (m['ready'] as BleJson).entries) {
          if (!_state!.participantIds.contains(entry.key)) continue;
          ready[entry.key] = (entry.value as List).cast<int>().toSet();
        }
        _state = _copy(
          _state!,
          ready: ready,
          transfers: RideSnapshot.readTrackTransfers(m['transfers']),
        );
        _observeAvailableTracks();
        _events.add(RideTrackAvailabilityEvent(_state!));
      case 'barrier':
        if (_connected) _post(actor, {'t': 'barrierAck', 'id': m['id'] as int});
      case 'beat':
        if (_connected && matchesTimeline()) _verifiedHeartbeat(actor);
      case 'pong':
        final c = m['c'] as int;
        if (!_probes.remove(c)) return;
        final rtt = _clock.elapsedMilliseconds - c;
        if (rtt >= 10000 || (_connected && !hostLinkFresh)) {
          expireSilentHost();
          return;
        }
        _samples.add((rtt: rtt, offset: (m['h'] as int) - c - rtt ~/ 2));
        if (_samples.length > 8) _samples.removeAt(0);
        final measured = _samples
            .reduce((a, b) => a.rtt < b.rtt ? a : b)
            .offset;
        if (_state != null && _state!.epoch != _bridge!.candidateEpoch) {
          _candidateOffset = measured;
        } else {
          _offset = measured;
        }
        _probeSentAt = c;
        _synced = true;
        if (_connected && matchesTimeline()) _verifiedHeartbeat(actor);
      case 'snapshot':
        final s = RideSnapshot.fromJson(m['s'] as BleJson);
        if (!_synced ||
            _probeSentAt == null ||
            _clock.elapsedMilliseconds - _probeSentAt! >= 10000 ||
            s.sessionId != _bridge!.connection.sessionId ||
            s.hostId != actor ||
            s.mode != RideMode.nearby ||
            s.queue.any((t) => t.durationMs <= 0) ||
            s.epoch != _bridge!.candidateEpoch ||
            !s.participantIds.contains(_bridge!.connection.participantId) ||
            s.participantIds.length > 8 ||
            s.epoch < (_state?.epoch ?? 0) ||
            s.sequence < (_state?.sequence ?? 0)) {
          return;
        }
        final handingOff = _state != null && s.epoch > _state!.epoch;
        final base = _bridge!.signedBaseSequence;
        if (s.epoch > 1 &&
            (base == null ||
                m['baseSequence'] != base ||
                s.sequence <= base ||
                (handingOff && base < _state!.sequence))) {
          throw const FormatException('Invalid successor snapshot sequence');
        }
        if (s.backupHostId != (s.epoch == 1 ? backupHostId : null)) {
          throw const FormatException('Backup differs from invite');
        }
        if (_state != null &&
            (s.queue.length != _state!.queue.length ||
                s.queue.indexed.any(
                  (pair) => pair.$2.sha256 != _state!.queue[pair.$1].sha256,
                ))) {
          ++_authorityGeneration;
        }
        _state = s;
        final pending = _pendingRecord;
        if (pending != null && s.sequence >= pending.state.sequence) {
          _pendingRecord = null;
          _backupSequence = s.sequence;
        }
        if (s.epoch > 1) {
          _recoveryWindow?.cancel();
          _recoveryWindow = null;
        }
        _bridge!.markSnapshotReady(actor);
        _receivedRevision = m['revision'] as int?;
        _verifiedHeartbeat(actor);
        if (handingOff) {
          _offset = _candidateOffset ?? _offset;
          _candidateOffset = null;
          _events.add(RideHostChangedEvent(hostId: actor, epoch: s.epoch));
        }
        _anchor = m['at'] as int;
        _online();
        _observeAvailableTracks();
        _emitSnapshot();
      case 'members':
        if (!_connected) return;
        final ids = (m['ids'] as List).cast<String>();
        if (ids.length > 8 || !ids.contains(actor)) {
          throw const FormatException();
        }
        final old = _state!.participantIds;
        _state = _copy(
          _state!,
          members: ids,
          ready: {
            for (final id in ids)
              if (old.contains(id))
                id: _state!.readyTrackIndexes[id] ?? const <int>{},
          },
          transfers: {
            for (final entry in _state!.trackTransfers.entries)
              if (ids.contains(entry.key)) entry.key: entry.value,
          },
        );
        _events.add(RideTrackAvailabilityEvent(_state!));
        for (final id in {...old, ...ids}) {
          if (old.contains(id) != ids.contains(id)) {
            _events.add(
              RideParticipantEvent(participantId: id, joined: ids.contains(id)),
            );
          }
        }
      case 'accepted':
        if (!_connected) return;
        final cmd = PlaybackCommand.fromJson(m['cmd'] as BleJson);
        if (!_state!.acceptsCommand(cmd)) return;
        if (cmd.epoch != _state!.epoch ||
            cmd.sequence != _state!.sequence + 1) {
          _post(actor, {'t': 'sync'});
          return;
        }
        _apply(cmd);
      case 'result':
        final pending = _requests.remove(m['r']);
        if (m['ok'] == true) {
          pending?.complete();
        } else {
          pending?.completeError(
            StateError('The host rejected the playback request'),
          );
        }
    }
  }

  void _acceptRoomEnd(String actor, BleJson message) {
    final state = _state;
    final bridge = _bridge;
    final sessionId = message['sessionId'];
    final epoch = message['epoch'];
    if (_host ||
        !_connected ||
        !_synced ||
        state == null ||
        bridge == null ||
        message['id'] is! String ||
        actor != _hostId ||
        actor != state.hostId ||
        sessionId != invite.sessionId ||
        sessionId != state.sessionId ||
        epoch is! int ||
        epoch != state.epoch ||
        epoch != bridge.authorityEpoch) {
      return;
    }

    // This terminal flag disarms takeover before the ordered ACK is sent.
    // Bridge.stop queues its leave handshake behind this frame.
    _roomEnded = true;
    _heartbeat?.cancel();
    _retry?.cancel();
    _post(actor, {
      't': 'endAck',
      'id': message['id'],
      'sessionId': sessionId,
      'epoch': epoch,
    });
    _connected = _synced = false;
    _availability.reset();
    _probes.clear();
    _failRequests();
    _events.add(
      RideRoomEndedEvent(
        sessionId: state.sessionId,
        hostId: actor,
        epoch: state.epoch,
      ),
    );
    _connection(RideConnectionStatus.disconnected);
  }

  void _receiveTrackControl(String actor, BleJson message) {
    final body = message['body'];
    final binding = trackPeerBinding(actor);
    if (binding != null &&
        !message.containsKey('to') &&
        !message.containsKey('from') &&
        _validTransferMetadata(body)) {
      _events.add(NearbyTrackControlEvent(actor, binding, body as BleJson));
    }
  }

  static final _hashPattern = RegExp(r'^[a-f0-9]{64}$');

  void _observeAvailableTracks() {
    final bridge = _bridge!;
    final state = _state!;
    final participant = bridge.connection.participantId;
    _availability.observe(state, bridge, participant, (hashes) async {
      if (_bridge != bridge || !_connected || _state!.epoch != state.epoch) {
        throw StateError('The nearby authority changed');
      }
      if (_host) {
        _setAvailableTracks(participant, hashes);
      } else {
        await bridge.send(_hostId!, {
          't': 'trackHashes',
          'epoch': state.epoch,
          'hashes': hashes.toList(),
        });
      }
    });
  }

  bool _setAvailableTracks(String actor, Set<String> hashes) {
    final state = _state!;
    final indexes = {
      for (final (index, track) in state.queue.indexed)
        if (hashes.contains(track.sha256)) index,
    };
    final previous = state.readyTrackIndexes[actor];
    if (previous != null &&
        indexes.length == previous.length &&
        indexes.containsAll(previous)) {
      return false;
    }
    _state = _copy(state, ready: {...state.readyTrackIndexes, actor: indexes});
    _observeAvailableTracks();
    _publishTrackAvailability();
    return true;
  }

  void _publishTrackAvailability() {
    for (final peer in _readyPeers) {
      _sendTrackAvailability(peer);
    }
    _events.add(RideTrackAvailabilityEvent(_state!));
  }

  void _clearTrackTransfers() {
    final state = _state;
    if (state == null || state.trackTransfers.isEmpty) return;
    final cleared = _state = _copy(state, transfers: const {});
    _events.add(RideTrackAvailabilityEvent(cleared));
  }

  void _sendTrackAvailability(String peer) {
    final state = _state!;
    _post(peer, {
      't': 'trackAvailability',
      'epoch': state.epoch,
      'ready': state.readyTrackIndexes.map(
        (id, items) => MapEntry(id, items.toList()),
      ),
      'transfers': state.encodeTrackTransfers(),
    });
  }

  // Publish timeline and monotonic anchor together. Membership must not
  // wait for a scheduled play/pause deadline, even on the first snapshot.
  // Tells RideController about the newest state.
  void _emitSnapshot() =>
      _events.add(RideSnapshotEvent(_state!, effectiveAtRoomMs: _anchor));

  void _sendSnapshot(String actor) {
    _snapshotRevision.update(actor, (n) => n + 1, ifAbsent: () => 1);
    final at = math.max(_anchor, roomTimeMs());
    _post(actor, {
      't': 'snapshot',
      'at': at,
      's': _project(at).toJson(),
      'revision': _snapshotRevision[actor],
      if (_predecessorSequence != null) 'baseSequence': _predecessorSequence,
    });
  }

  RideSnapshot _project(int at) => _projectAt(_state!, at, _anchor);

  // Works out where the song is at a given moment: the last known position plus the
  // time that has passed since.
  RideSnapshot _projectAt(RideSnapshot s, int at, int anchor) {
    if (!s.isPlaying || s.currentTrackId == null) return s;
    final duration = s.currentTrack!.durationMs;
    if (duration <= 0) {
      return _copy(s, position: 0, playing: false);
    }
    final position = math.min<int>(
      duration,
      s.positionMs + math.max<int>(0, at - anchor),
    );
    return _copy(s, position: position, playing: position < duration);
  }

  RideSnapshot _copy(
    RideSnapshot s, {
    Iterable<String>? members,
    int? position,
    int? sequence,
    String? track,
    bool? playing,
    Map<String, Set<int>>? ready,
    Map<String, Map<int, TrackTransferStatus>>? transfers,
  }) => RideSnapshot(
    sessionId: s.sessionId,
    mode: s.mode,
    hostId: s.hostId,
    backupHostId: s.backupHostId,
    epoch: s.epoch,
    sequence: sequence ?? s.sequence,
    queue: s.queue,
    currentTrackId: track ?? s.currentTrackId,
    positionMs: position ?? s.positionMs,
    isPlaying: playing ?? s.isPlaying,
    participantIds: members ?? s.participantIds,
    readyTrackIndexes: ready ?? s.readyTrackIndexes,
    trackTransfers: transfers ?? s.trackTransfers,
  );

  @override
  Future<void> send(PlaybackCommand command) async {
    if (!hostLinkFresh || _roomEnded || ending || awaitingBackup) {
      throw StateError('Nearby ride is disconnected');
    }
    final actor = _bridge!.connection.participantId;
    if (_host) {
      await _order(actor, command);
      return;
    }
    final request = ++_requestId;
    final done = _requests[request] = Completer<void>();
    try {
      _post(_hostId!, {'t': 'request', 'r': request, 'cmd': command.toJson()});
      await done.future.timeout(const Duration(seconds: 12));
    } finally {
      _requests.remove(request);
    }
  }

  Future<void> removeQueueTrack(int epoch, int sequence, String trackId) async {
    final state = _state;
    if (!_host ||
        !_connected ||
        _roomEnded ||
        ending ||
        awaitingBackup ||
        state == null ||
        state.epoch != epoch ||
        state.sequence != sequence ||
        _anchor > roomTimeMs() ||
        _queuedControls != 0 ||
        currentSnapshot!.isPlaying ||
        state.currentTrackId == trackId ||
        !state.queue.any((t) => t.id == trackId)) {
      throw StateError(
        'Pause, check the current queue and retry while parked.',
      );
    }
    final retained = state.queue.indexed
        .where((pair) => pair.$2.id != trackId)
        .toList();
    final reduced = RideSnapshot(
      sessionId: state.sessionId,
      mode: state.mode,
      hostId: state.hostId,
      backupHostId: state.backupHostId,
      epoch: epoch,
      sequence: sequence + 1,
      queue: retained.map((pair) => pair.$2),
      currentTrackId: state.currentTrackId,
      positionMs: state.positionMs,
      isPlaying: state.isPlaying,
      participantIds: state.participantIds,
      readyTrackIndexes: {
        for (final id in state.participantIds)
          id: {
            for (final (index, pair) in retained.indexed)
              if (state.readyTrackIndexes[id]?.contains(pair.$1) == true) index,
          },
      },
    );
    await _replicateChange(
      anchor: () => _anchor,
      valid: () => identical(state, _state) && _host && _connected && !ending,
      build: (_) => reduced,
      publish: (next, at, replica) {
        _state = next;
        _anchor = at;
        ++_authorityGeneration;
        for (final peer in _readyPeers) {
          if (peer != replica) _sendSnapshot(peer);
        }
        _emitSnapshot();
        _observeAvailableTracks();
      },
    );
  }

  void _sendEnd(String actor) {
    if (_endReceipts.contains(actor)) return;
    _endPeers.add(actor);
    _post(actor, {
      't': 'endRoom',
      'sessionId': _state!.sessionId,
      'epoch': _state!.epoch,
      'id': _endId,
    });
  }

  /// Notify every authenticated, connected participant before the host
  /// disconnects. A host loss without this signal still follows backup policy.
  Future<void> endRoom() async {
    if (!_host) {
      throw StateError('Only the current nearby host can end the room');
    }
    if (_roomEnded) return;
    final state = _state;
    final bridge = _bridge;
    if (state == null || bridge == null || !_connected || _staleAuthority) {
      throw StateError(
        'Could not end the nearby ride because the host link or authority is stale. Reconnect while parked and retry; this ride remains active.',
      );
    }
    if (state.mode != RideMode.nearby ||
        state.sessionId != invite.sessionId ||
        state.hostId != bridge.connection.participantId ||
        state.epoch != bridge.authorityEpoch) {
      throw StateError(
        'Could not confirm the current nearby room. Reconnect while parked and retry; this ride remains active.',
      );
    }

    if (_endWait != null) {
      throw StateError('Waiting for riders to confirm the end.');
    }
    if (_leaseExpired && !ending) {
      await _retirePrimary();
      throw StateError(
        'Host authority expired. Rejoin the backup while parked.',
      );
    }
    _endId ??= nearbyNonce();
    _endPeers.addAll(bridge.actors);
    if (_leaseAt != null && backupHostId != null) _endPeers.add(backupHostId!);
    final wait = _endWait = Completer<void>();
    try {
      for (final actor in _endPeers.difference(_endReceipts)) {
        if (_readyPeers.contains(actor)) _sendEnd(actor);
      }
      if (!_endReceipts.containsAll(_endPeers)) {
        await wait.future.timeout(const Duration(seconds: 6), onTimeout: () {});
      }
      if (_bridge != bridge ||
          !_connected ||
          bridge.authorityEpoch != state.epoch ||
          !_endReceipts.containsAll(_endPeers)) {
        throw StateError(
          'Ride end is unconfirmed. Reconnect nearby and retry End ride, or leave only this phone. Other riders may continue.',
        );
      }
      _roomEnded = true;
      _heartbeat?.cancel();
      _primaryLease?.cancel();
      _retry?.cancel();
    } finally {
      _endWait = null;
    }
  }

  void _endBarrier(String id) {
    final done = _barriers.remove(id);
    if (done != null && !done.isCompleted) done.complete();
  }

  // Lets one button press through at a time, so all phones see the same order.
  Future<void> _order(String actor, PlaybackCommand cmd) {
    if (_queuedControls >= 4) {
      return Future.error(StateError('Nearby controls are busy'));
    }
    ++_queuedControls;
    final generation = _authorityGeneration;
    final binding = _bridge?.bindingFor(actor);
    final operation = _ordering
        .then((_) => _accept(actor, cmd, generation, binding))
        .whenComplete(() {
          --_queuedControls;
        });
    _ordering = operation.catchError((Object _) {});
    return operation;
  }

  // A prepared intent has no effect on playback. Once recorded, the backup
  // promotes from the proposed state if the primary is lost before deciding.
  Future<void> _replicateChange({
    required RideSnapshot Function(int at) build,
    required void Function(RideSnapshot next, int at, String? replica) publish,
    required int Function() anchor,
    required bool Function() valid,
    bool scheduled = false,
  }) async {
    if (!valid() || _replication != null) {
      throw StateError('The ride changed. Retry the control.');
    }
    if (_leaseAt == null) {
      final at = anchor();
      publish(build(at), at, null);
      return;
    }
    final b = _bridge!;
    final backup = backupHostId!;
    final link = b.bindingFor(backup);
    final roster = _confirmedRoster;
    if (link == null || roster == null || !hasConfirmedBackup) {
      throw StateError(
        'The backup is unavailable. The shared timeline has not changed.',
      );
    }
    final base = _state!.sequence;
    final generation = _authorityGeneration;
    final p = _replication = (
      id: nearbyNonce(),
      next: base + 1,
      roster: roster,
      link: link,
      ready: Completer<void>(),
      recorded: Completer<void>(),
    );
    bool current() =>
        _replication == p &&
        _bridge == b &&
        _host &&
        _connected &&
        generation == _authorityGeneration &&
        _state?.sequence == base &&
        !ending &&
        hasConfirmedBackup &&
        identical(link, b.bindingFor(backup)) &&
        valid();
    const roundTrip = Duration(milliseconds: 1800);
    Future<void> exchange(BleJson message, Completer<void> ack) async {
      await Future.wait<void>([
        b.send(backup, {
          ...message,
          'id': p.id,
          'sessionId': invite.sessionId,
          'epoch': 1,
          'roster': roster,
          'sequence': p.next,
        }),
        ack.future,
      ], eagerError: true).timeout(roundTrip);
      if (!current()) throw StateError('The backup or current ride changed.');
    }

    void decide(int sequence) {
      if (_bridge != b || !_host || !identical(link, b.bindingFor(backup))) {
        return;
      }
      _post(backup, {
        't': 'replicaDecision',
        'id': p.id,
        'sessionId': invite.sessionId,
        'epoch': 1,
        'sequence': sequence,
      });
    }

    late final int at;
    late final RideSnapshot next;
    try {
      await exchange({'t': 'replicaPrepare'}, p.ready);
      // Preserve the measured group lead even if recording takes the full
      // round trip. The queue is already shared for ordinary playback.
      at = anchor() + (scheduled ? roundTrip.inMilliseconds : 0);
      next = build(at);
      await exchange({
        't': 'replicaRecord',
        'at': at,
        if (scheduled) ...{
          'track': next.currentTrackId,
          'position': next.positionMs,
          'playing': next.isPlaying,
        } else
          's': next.toJson(),
      }, p.recorded);
      if (scheduled && at - roomTimeMs() < 400) {
        throw StateError('The control deadline passed.');
      }
    } on Object {
      decide(base);
      throw StateError(
        'The backup did not confirm this change in time. The shared timeline has not changed.',
      );
    } finally {
      if (identical(_replication, p)) _replication = null;
    }
    // Decide before notifying ordinary riders, with no async gap. A missing
    // decision is recovered by the next probe or the retirement checkpoint.
    _confirmedSequence = next.sequence;
    decide(next.sequence);
    publish(next, at, backup);
  }

  // The host runs one button press:
  // 1. check that it is allowed
  // 2. send a "barrier" to every rider and measure how long the answers take
  // 3. choose a moment far enough ahead that everyone gets the command in time
  // 4. save it on the backup phone first, then tell everyone
  Future<void> _accept(
    String actor,
    PlaybackCommand request,
    int generation,
    Object? binding,
  ) async {
    if (generation != _authorityGeneration ||
        !_connected ||
        !_host ||
        ending ||
        awaitingBackup) {
      throw StateError('Authority changed');
    }
    final s = _state!;
    if (request.sessionId != s.sessionId ||
        request.epoch != s.epoch ||
        request.actorId != actor ||
        s.currentTrackId == null ||
        (request.trackId != null && request.trackId != s.currentTrackId) ||
        (request.action == PlaybackAction.seek && request.positionMs == null) ||
        (request.positionMs ?? 0) < 0) {
      throw StateError('Invalid nearby command');
    }
    // A FIFO round trip flushes earlier snapshots and measures current group
    // delivery time. A slow or unresponsive participant rejoins via snapshot.
    ++_barrierId;
    final watch = Stopwatch()..start();
    final waits = <Future<void>>[];
    // Track the exact subscribed link and its last queued snapshot. Later
    // arrivals or replacement links get the resulting snapshot for catch-up.
    final cohort = {
      for (final peer in _readyPeers)
        peer: (
          binding: _bridge!.bindingFor(peer),
          revision: _snapshotRevision[peer],
        ),
    };
    for (final peer in cohort.keys) {
      final done = _barriers[peer] = Completer<void>();
      waits.add(done.future);
      _post(peer, {'t': 'barrier', 'id': _barrierId});
    }
    await Future.wait(waits).timeout(
      const Duration(milliseconds: 1800),
      onTimeout: () {
        for (final peer in _barriers.keys.toList()) {
          _endBarrier(peer);
          _bridge?.evict(peer);
        }
        return <void>[];
      },
    );
    if (generation != _authorityGeneration ||
        ending ||
        awaitingBackup ||
        !_connected ||
        !_host ||
        !_state!.participantIds.contains(actor) ||
        (actor != _state!.hostId &&
            (binding == null ||
                !identical(binding, _bridge!.bindingFor(actor))))) {
      throw StateError('Requester or authority changed');
    }
    final lead = (450 + watch.elapsedMilliseconds * 2 + 45 * cohort.length)
        .clamp(700, 4000);
    final base = _state!;
    await _replicateChange(
      build: (at) => planPlayback(_project(at), request),
      anchor: () => math.max(_anchor, roomTimeMs() + lead),
      valid: () =>
          identical(base, _state) &&
          generation == _authorityGeneration &&
          _connected &&
          _host &&
          !ending,
      scheduled: true,
      publish: (next, at, replica) {
        final cmd = PlaybackCommand(
          sessionId: next.sessionId,
          epoch: next.epoch,
          sequence: next.sequence,
          actorId: actor,
          action: request.action,
          trackId: next.currentTrackId,
          positionMs: next.positionMs,
          executeAtRoomMs: at,
          isPlaying: next.isPlaying,
        );
        _state = next;
        _anchor = at;
        _events.add(RideCommandEvent(cmd));
        for (final peer in _readyPeers) {
          if (peer == replica) continue;
          final measured = cohort[peer];
          if (measured != null &&
              measured.binding != null &&
              identical(measured.binding, _bridge!.bindingFor(peer)) &&
              measured.revision == _snapshotRevision[peer]) {
            _post(peer, {'t': 'accepted', 'cmd': cmd.toJson()});
          } else {
            _sendSnapshot(peer);
          }
        }
      },
    );
  }

  // A rider follows a command from the host.
  void _apply(PlaybackCommand c) {
    _state = _copy(
      _state!,
      sequence: c.sequence,
      track: c.trackId,
      position: c.positionMs,
      playing:
          c.isPlaying ??
          switch (c.action) {
            PlaybackAction.play => true,
            PlaybackAction.pause => false,
            _ => _project(c.executeAtRoomMs).isPlaying,
          },
    );
    _anchor = c.executeAtRoomMs;
    _events.add(RideCommandEvent(c));
  }

  void _failRequests() {
    for (final peer in _barriers.keys.toList()) {
      _endBarrier(peer);
    }
    for (final done in _requests.values) {
      done.completeError(StateError('Nearby connection lost'));
    }
    _requests.clear();
  }

  void beginDeparture() {
    final b = _bridge;
    if (b == null || !b.isDesignatedBackup || _releasing) return;
    _releasing = true;
    _backupSnapshotReady = false;
    _retry?.cancel();
    if (_entered && !_roomEnded) _releaseOperation = _releaseBackup(b);
  }

  Future<void> _releaseBackup(NativeBleBridge b) async {
    _releaseId = nearbyNonce();
    final receipt = _releaseReceipt = Completer<void>();
    try {
      await Future.wait<void>([
        b.send(invite.primary.actor, {
          't': 'releaseBackup',
          'id': _releaseId,
          'sessionId': invite.sessionId,
          'epoch': b.authorityEpoch,
        }),
        receipt.future,
      ], eagerError: true).timeout(const Duration(seconds: 2));
    } on Object {
      departureWarning = 'Left on this phone. The primary did not confirm backup release. Group authority is uncertain.';
    } finally {
      _releaseReceipt = null;
    }
  }

  @override
  Future<void> disconnect() async {
    final b = _bridge;
    if (b == null) return;
    beginDeparture();
    await _releaseOperation;
    ++_authorityGeneration;
    _clearTrackTransfers();
    _connection(RideConnectionStatus.disconnected);
    _bridge = null;
    _availability.reset();
    _heartbeat?.cancel();
    _retry?.cancel();
    _primaryLease?.cancel();
    _recoveryWindow?.cancel();
    if (_endWait?.isCompleted == false) _endWait!.complete();
    _readyPeers.clear();
    _probes.clear();
    _hostId = null;
    _entered = _connected = false;
    _failRequests();
    if (_entry?.isCompleted == false) {
      _entry!.completeError(StateError('Nearby entry cancelled'));
    }
    await b.stop();
  }

  Future<void> dispose() async {
    await disconnect();
    await _events.close();
    await _statuses.close();
  }
}
