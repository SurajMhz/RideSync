// The brain of the app. The screens call it, and it talks to all other parts:
// music on this phone       LibraryController, TrackRepository
// sound                     JustAudioEngine, RideAudioHandler
// online ride               OnlineRideCoordinator -> OnlineRideTransport
// Bluetooth ride            OfflineBleTransport, BackupHostController
// sending songs             TrackTransferService
//
// Read it in this order:
// 1. RideControllerState is everything a screen needs to know
// 2. createRide and joinRide start a ride
// 3. submitPlaybackAction runs when someone presses a button
// 4. _handleRideEvent runs when news comes in from the ride
// 5. _reconcile and _applyTimeline make this phone's music match the group

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../features/library/library_controller.dart';
import '../../features/library/track_repository.dart';
import '../../features/library/track_transfer_service.dart';
import '../audio/audio_engine.dart';
import '../audio/just_audio_engine.dart';
import '../audio/ride_audio_handler.dart';
import '../models/playback_command.dart';
import '../models/ride_snapshot.dart';
import '../models/track_info.dart';
import '../transport/offline_ble_transport.dart';
import '../transport/online_ride_transport.dart';
import '../transport/ride_transport.dart';
import 'backup_host_controller.dart';
import 'online_ride_coordinator.dart';
import 'ride_server.dart';

final class RideControllerState {
  const RideControllerState({
    required this.snapshot,
    required this.connectionStatus,
    required this.hasFreshSnapshot,
    required this.isHost,
    required this.canStart,
    required this.canOpenPlayer,
    required this.errorMessage,
    required this.syncMessage,
    required this.inviteCode,
    required this.nearbyInvitePayload,
    required this.nearbyStatus,
    required this.backupMessage,
    required this.backupRosterCurrent,
    required this.backupHostLost,
    required this.backupSecondsRemaining,
    required this.incomingOffers,
    required this.directNearbyPeerIds,
    required this.audioState,
    required this.localVolume,
  });

  final RideSnapshot? snapshot;
  final RideConnectionStatus connectionStatus;
  final bool hasFreshSnapshot;
  final bool isHost;
  final bool canStart;
  final bool canOpenPlayer;
  final String? errorMessage;
  final String? syncMessage;
  final String? inviteCode;
  final String? nearbyInvitePayload;
  final NearbyStatus? nearbyStatus;
  final String? backupMessage;
  final bool backupRosterCurrent;
  final bool backupHostLost;
  final int backupSecondsRemaining;
  final List<TrackTransferOffer> incomingOffers;
  final List<String> directNearbyPeerIds;
  final AudioPlayerState audioState;
  final double localVolume;

  bool get isActive => snapshot != null;
  bool get controlsConnected =>
      connectionStatus == RideConnectionStatus.connected &&
      hasFreshSnapshot &&
      snapshot != null;
  bool get isReconnecting =>
      isActive && connectionStatus != RideConnectionStatus.connected;
}

/// Coordinates app, lock-screen, and earbud controls through one ride path.
/// Transport snapshots and readiness remain authoritative.
class RideController extends ChangeNotifier {
  // Use the same tolerance when deciding to correct playback and when
  // checking that the correction succeeded.
  static const _allowedDriftMs = 250;

  RideController({
    required LibraryController library,
    required TrackRepository repository,
    required JustAudioEngine engine,
    required RideAudioHandler audioHandler,
    Uri? onlineServerUrl,
  }) : this._(library, repository, engine, audioHandler, onlineServerUrl);

  RideController._(
    this._library,
    this._repository,
    this._engine,
    this._audioHandler,
    Uri? onlineServerUrl,
  ) : _defaultServerUrl =
          onlineServerUrl ??
          Uri.parse(
            const String.fromEnvironment(
              'RIDESYNC_SERVER_URL',
              defaultValue: 'ws://10.0.2.2:8080',
            ),
          ),
      _audioState = _engine.currentState {
    _engine.groupActive = () => _transport != null;
    _serverReady = _loadRideServer();
    _library.addListener(_onLibraryChanged);
    _audioSubscription = _engine.states.listen(
      (state) {
        if (_disposed) return;
        _audioState = state;
        if (_engine.completed &&
            _playingTimeline?.$4 == _engine.currentTrack?.sha256) {
          _completedTimeline = _playingTimeline;
        }
        if (_audioBlocked != _engine.blocked) {
          _audioBlocked = _engine.blocked;
          _invalidateApply();
          if (!_audioBlocked) _reconcile();
        }
        _emit();
      },
      onError: (Object error, StackTrace stack) {
        _invalidateApply();
        _setError('The local audio file could not be played.');
      },
    );
  }

  final LibraryController _library;
  final TrackRepository _repository;
  final JustAudioEngine _engine;
  final RideAudioHandler _audioHandler;
  final Uri _defaultServerUrl;
  late final Future<void> _serverReady;
  Uri? _selectedServerUrl;
  bool _serverBusy = true;
  Uri get onlineServerUrl => _selectedServerUrl ?? _defaultServerUrl;
  bool get canEditRideServer =>
      !_serverBusy && !_disposed && _transport == null && !_closingRide;
  final _events = StreamController<RideControllerState>.broadcast(sync: true);
  final _preparedBackups = <String, NearbyIdentity>{};

  RideSnapshot? _snapshot;
  RideTransport? _transport;
  OnlineRideCoordinator? _online;
  OfflineBleTransport? _offline;
  TrackTransferService? _transfers;
  BackupHostController? _backup;
  StreamSubscription<RideEvent>? _rideSubscription;
  StreamSubscription<NearbyStatus>? _nearbySubscription;
  StreamSubscription<TrackTransferEvent>? _transferSubscription;
  StreamSubscription<AudioPlayerState>? _audioSubscription;
  RideConnectionStatus _connectionStatus = RideConnectionStatus.disconnected;
  NearbyStatus? _nearbyStatus;
  AudioPlayerState _audioState;
  String? _participantId;
  String? _inviteCode;
  String? _nearbyInvitePayload;
  String? _errorMessage;
  String? _syncMessage;
  double _localVolume = 1;
  // Goes up when a ride starts or ends. Slow work remembers the old number and stops
  // if it has changed. _audioApplyRevision does the same for player actions.
  int _sessionGeneration = 0;
  int _audioApplyRevision = 0;
  // The moment when the position in _snapshot is exactly right.
  int _anchor = 0;
  int? _applying;
  bool _audioBlocked = false;
  bool _checkingOutput = false;
  Timer? _driftCheck;
  final _labels = <String, String>{};
  bool get checkingOutput => _checkingOutput;
  bool get needsOutputCheck => _engine.needsOutputCheck;
  bool get interrupted => _engine.interrupted;
  bool get ending => _offline?.ending == true;
  List<String> get damagedTracks => _library.damaged;

  String riderName(String id) {
    final name = _labels.putIfAbsent(id, () {
      final digest = sha256.convert(utf8.encode(id)).toString().toUpperCase();
      var suffix = digest.substring(0, 6);
      var serial = 1;
      while (_labels.containsValue('Rider $suffix')) {
        suffix = '${digest.substring(0, 6)}-${++serial}';
      }
      return 'Rider $suffix';
    });
    return id == _participantId ? 'You · $name' : name;
  }

  (int, int, int, String)? _playingTimeline, _completedTimeline;
  TrackTransferOffer? get receivingOffer => _transfers?.receivingOffer;
  bool get receivingBytes => _transfers?.receivingBytes == true;
  int? _lastAppliedSequence;
  int? _lastAppliedEpoch;
  bool _hasFreshSnapshot = false;
  bool _needsSnapshotResync = true;
  bool _closingRide = false;
  bool _disposed = false;

  Stream<RideControllerState> get events => _events.stream;
  RideControllerState get state => _buildState();
  RideSnapshot? get snapshot => _snapshot;
  List<TrackInfo> get localTracks => _library.tracks;
  bool get isActive => _transport != null && _snapshot != null;
  String? get participantId => _participantId;

  /// Only this phone's own file check is known here. Other riders' checks are
  /// not part of the room protocol.
  bool isCheckingTrack(String participantId, String sha256) =>
      participantId == _participantId &&
      _transport?.availability.isChecking(sha256) == true;
  int roomTimeMs() => _roomTimeMs();

  Future<void> refreshLibrary() async {
    try {
      await _library.refresh();
    } on Object catch (error) {
      _setError(_friendlyError(error));
    }
  }

  Future<void> _loadRideServer() async {
    _selectedServerUrl = await RideServer.load();
    _serverBusy = false;
    _emit();
  }

  Future<bool> setRideServer(String? address) async {
    if (!canEditRideServer) {
      throw StateError('Leave the ride before changing its server.');
    }
    final next = address == null ? null : RideServer.parse(address);
    final previous = onlineServerUrl;
    _serverBusy = true;
    _selectedServerUrl = next;
    _emit();
    final saved = await RideServer.save(next);
    _serverBusy = false;
    if (!_disposed && onlineServerUrl != previous) {
      unawaited(recoverOnlineDepartures());
    }
    _emit();
    return saved;
  }

  Future<void> recoverOnlineDepartures() async {
    await _serverReady;
    if (_disposed) return;
    final endpoint = onlineServerUrl;
    final released = await OnlineRideTransport.releaseAbandoned(endpoint);
    if (!released &&
        !_disposed &&
        _transport == null &&
        onlineServerUrl == endpoint) {
      _setError(
        'An earlier online departure is unconfirmed. RideSync will retry on the next launch.',
      );
    }
  }

  Future<void> retryNearby() async {
    if (_disposed || _offline == null || _closingRide) return;
    _errorMessage = null;
    await _offline!.retryDiscovery();
    _emit();
  }

  void onResume() {
    if (_disposed) return;
    unawaited(_engine.refreshOutput());
    _offline?.reconcileForeground();
    if (_offline != null &&
        !_offline!.hostLinkFresh &&
        _nearbyStatus?.state != NearbyState.permissionDenied) {
      unawaited(retryNearby());
    }
    _reconcile();
  }

  // Collects everything the screens show into one object.
  RideControllerState _buildState() {
    final snapshot = _snapshot;
    final current = snapshot?.currentTrack;
    final hasLocalFile = _localTrackFor(current) != null;
    // Start checks the group. Open player checks that this phone has
    // actually applied the latest command and started playing.
    final canStart =
        snapshot != null &&
        !snapshot.isPlaying &&
        !_checkingOutput &&
        !_engine.blocked &&
        stateControlsConnected &&
        current != null &&
        current.durationMs > 0 &&
        hasLocalFile &&
        snapshot.everyoneReady(current.id);
    final canOpenPlayer =
        snapshot != null &&
        snapshot.isPlaying &&
        _lastAppliedSequence == snapshot.sequence &&
        _lastAppliedEpoch == snapshot.epoch &&
        !_needsSnapshotResync &&
        _engine.currentState.isPlaying &&
        _timelineConnected &&
        hasLocalFile;
    final incoming = List<TrackTransferOffer>.unmodifiable(
      _transfers?.incomingOffers ?? const <TrackTransferOffer>[],
    );
    final peerIds = <String>[];
    final offline = _offline;
    if (offline != null &&
        snapshot != null &&
        stateControlsConnected &&
        !snapshot.isPlaying) {
      for (final id in snapshot.participantIds) {
        if (id != _participantId && offline.trackPeerBinding(id) != null) {
          peerIds.add(id);
        }
      }
    }
    final backup = _backup;
    return RideControllerState(
      snapshot: snapshot,
      connectionStatus: _connectionStatus,
      hasFreshSnapshot:
          _hasFreshSnapshot &&
          !ending &&
          offline?.awaitingBackup != true &&
          offline?.hostLinkFresh != false,
      isHost:
          _participantId != null &&
          snapshot?.hostId == _participantId &&
          offline?.retiredPrimary != true,
      canStart: canStart,
      canOpenPlayer: canOpenPlayer,
      errorMessage: _errorMessage,
      syncMessage: _engine.interrupted
          ? 'Audio interrupted. Waiting for your phone to release audio.'
          : _engine.needsOutputCheck
          ? 'Output changed. Reconnect earphones and confirm the output while parked.'
          : _checkingOutput
          ? 'Playing a three-second sample on this phone only.'
          : _syncMessage,
      inviteCode: _inviteCode,
      nearbyInvitePayload: _nearbyInvitePayload,
      nearbyStatus: _nearbyStatus,
      backupMessage: offline?.retiredPrimary == true && snapshot?.epoch == 1
          ? 'You have stopped hosting. Rejoining the backup as a rider.'
          : offline?.awaitingBackup == true
          ? 'Waiting for the backup. Group controls are paused during handoff.'
          : backup?.message,
      backupRosterCurrent:
          offline?.hasConfirmedBackup == true || backup?.rosterCurrent == true,
      backupHostLost: backup?.hostLost ?? false,
      backupSecondsRemaining: backup?.secondsUntilTakeover ?? 10,
      incomingOffers: incoming,
      directNearbyPeerIds: List.unmodifiable(peerIds),
      audioState: _audioState,
      localVolume: _localVolume,
    );
  }

  bool get stateControlsConnected =>
      _timelineConnected && _offline?.awaitingBackup != true;

  bool get _timelineConnected =>
      _connectionStatus == RideConnectionStatus.connected &&
      _hasFreshSnapshot &&
      !ending &&
      _offline?.hostLinkFresh != false &&
      _snapshot != null;

  String newNearbySessionId() => _opaqueId('ride');

  /// Prepare a device public key descriptor for a nearby backup invitation.
  /// The identity is ephemeral to this app run; only the public descriptor is
  /// shown for the host to confirm while both riders are parked.
  Future<String> prepareNearbyBackup(String sessionId) async {
    final identity = await NearbyIdentity.forDevice(
      sessionId.trim(),
      _opaqueId('rider'),
    );
    if (_disposed) throw StateError('RideSync is closing.');
    _preparedBackups[identity.sessionId] = identity;
    return identity.payload;
  }

  String? preparedBackupPayload(String sessionId) =>
      _preparedBackups[sessionId]?.payload;

  Future<void> createRide(
    RideMode mode,
    List<TrackInfo> selectedTracks, {
    String? nearbySessionId,
    String? nearbyBackupDescriptor,
  }) async {
    if (_disposed) return;
    if (_transport != null || _closingRide) {
      throw StateError('A ride is already active or closing.');
    }
    _errorMessage = null;
    _syncMessage = null;
    if (selectedTracks.isEmpty) {
      throw StateError('Import and select at least one local track first.');
    }
    final hashes = await _repository.verifiedHashes(selectedTracks);
    if (_disposed) return;
    if (hashes.length !=
        selectedTracks.map((track) => track.sha256).toSet().length) {
      throw StateError(
        'One selected audio file is missing or no longer matches.',
      );
    }
    final queue = await _repository.synchronizedQueue(selectedTracks);
    if (_disposed) return;
    if (mode == RideMode.online) {
      await _createOnlineRide(queue);
    } else {
      await _createNearbyRide(
        queue,
        sessionId: nearbySessionId ?? newNearbySessionId(),
        backupDescriptor: nearbyBackupDescriptor,
      );
    }
  }

  Future<void> _createOnlineRide(List<TrackInfo> selectedTracks) async {
    await _serverReady;
    if (_disposed) return;
    final participant = _opaqueId('rider');
    final coordinator = OnlineRideCoordinator(
      serverUrl: onlineServerUrl,
      participantId: participant,
    );
    _online = coordinator;
    _participantId = participant;
    _attachTransport(coordinator.transport);
    final generation = _sessionGeneration;
    try {
      final room = await coordinator.createRide(selectedTracks);
      if (_disposed || generation != _sessionGeneration) return;
      _inviteCode = room.inviteCode;
      if (_snapshot == null) {
        _acceptSnapshot(
          room.snapshot,
          generation,
          authoritative: true,
          effectiveAtRoomMs: room.effectiveAtRoomMs,
        );
      }
      _emit();
    } on Object catch (error) {
      await _failedEntry(error, generation);
      rethrow;
    }
  }

  Future<void> _createNearbyRide(
    List<TrackInfo> selectedTracks, {
    required String sessionId,
    String? backupDescriptor,
  }) async {
    final participant = _opaqueId('rider');
    final NearbyIdentity? backup;
    if (backupDescriptor == null || backupDescriptor.trim().isEmpty) {
      backup = null;
    } else {
      backup = NearbyIdentity.parse(backupDescriptor.trim());
      if (backup.sessionId != sessionId || backup.actor == participant) {
        throw const FormatException(
          'The backup descriptor does not match this nearby ride.',
        );
      }
    }
    final transport = await OfflineBleTransport.host(
      sessionId: sessionId,
      participantId: participant,
      queue: selectedTracks,
      backup: backup,
    );
    if (_disposed) {
      await transport.dispose();
      return;
    }
    _participantId = participant;
    _offline = transport;
    _prepareNearbyServices(transport);
    _attachTransport(transport);
    _nearbyInvitePayload = transport.invite.payload;
    final generation = _sessionGeneration;
    try {
      await transport.connect(transport.invite.connectionFor(participant));
      if (_disposed || generation != _sessionGeneration) return;
      final snapshot = transport.currentSnapshot;
      if (_snapshot == null && snapshot != null) {
        _acceptSnapshot(
          snapshot,
          generation,
          authoritative: true,
          effectiveAtRoomMs: math.max(
            transport.snapshotEffectiveAtRoomMs,
            transport.roomTimeMs(),
          ),
        );
      }
      _emit();
    } on Object catch (error) {
      await _failedEntry(error, generation);
      rethrow;
    }
  }

  /// Join methods are chosen explicitly in the UI. A nearby payload is
  /// recognized by its private scheme; all other inputs are online short codes.
  Future<void> joinRide(
    String invite, {
    String? confirmedBackupDescriptor,
    String? onlineBackupClaimToken,
    bool designatedNearbyBackup = false,
  }) async {
    if (_disposed) return;
    if (_transport != null || _closingRide) {
      throw StateError('A ride is already active or closing.');
    }
    _errorMessage = null;
    _syncMessage = null;
    final value = invite.trim();
    if (value.isEmpty) throw const FormatException('Paste a ride invitation.');
    if (value.startsWith('ridesync://nearby/')) {
      await _joinNearbyRide(
        value,
        confirmedBackupDescriptor,
        designatedBackup: designatedNearbyBackup,
      );
    } else {
      await _joinOnlineRide(value, onlineBackupClaimToken);
    }
  }

  Future<void> _joinNearbyRide(
    String payload,
    String? backupDescriptor, {
    required bool designatedBackup,
  }) async {
    final invite = NearbyInvite.parse(payload);
    final prepared = _preparedBackups[invite.sessionId];
    final descriptor = backupDescriptor?.trim();
    if (invite.backup == null && descriptor != null && descriptor.isNotEmpty) {
      throw const FormatException(
        'This nearby invite has no designated backup.',
      );
    }
    final confirmed = invite.backup == null
        ? null
        : descriptor != null && descriptor.isNotEmpty
        ? NearbyIdentity.parse(descriptor)
        : prepared;
    if (invite.backup != null &&
        (confirmed == null || !invite.backup!.matches(confirmed))) {
      throw const FormatException(
        'Confirm the backup public descriptor from the backup phone first.',
      );
    }
    final isBackup =
        invite.backup != null &&
        (designatedBackup || prepared?.matches(invite.backup!) == true);
    if (isBackup && confirmed?.matches(invite.backup!) != true) {
      throw const FormatException(
        'The designated backup phone must confirm its own public descriptor.',
      );
    }
    final participant = isBackup ? confirmed!.actor : _opaqueId('rider');
    final transport = OfflineBleTransport.rider(
      invitePayload: payload,
      confirmedBackup: confirmed,
    );
    _participantId = participant;
    _offline = transport;
    _prepareNearbyServices(transport);
    _attachTransport(transport);
    _nearbyInvitePayload = payload;
    final generation = _sessionGeneration;
    try {
      await transport.connect(transport.invite.connectionFor(participant));
      if (_disposed || generation != _sessionGeneration) return;
      final snapshot = transport.currentSnapshot;
      if (_snapshot == null && snapshot != null) {
        _acceptSnapshot(
          snapshot,
          generation,
          authoritative: true,
          effectiveAtRoomMs: math.max(
            transport.snapshotEffectiveAtRoomMs,
            transport.roomTimeMs(),
          ),
        );
      }
      _emit();
    } on Object catch (error) {
      await _failedEntry(error, generation);
      rethrow;
    }
  }

  Future<void> _joinOnlineRide(String code, String? backupClaimToken) async {
    await _serverReady;
    if (_disposed) return;
    final participant = _opaqueId('rider');
    final coordinator = OnlineRideCoordinator(
      serverUrl: onlineServerUrl,
      participantId: participant,
    );
    _online = coordinator;
    _participantId = participant;
    _attachTransport(coordinator.transport);
    final generation = _sessionGeneration;
    try {
      final room = await coordinator.joinRide(
        code,
        backupClaimToken: backupClaimToken?.trim().isEmpty == true
            ? null
            : backupClaimToken?.trim(),
      );
      if (_disposed || generation != _sessionGeneration) return;
      _inviteCode = code.trim();
      if (_snapshot == null) {
        _acceptSnapshot(
          room.snapshot,
          generation,
          authoritative: true,
          effectiveAtRoomMs: room.effectiveAtRoomMs,
        );
      }
      _emit();
    } on Object catch (error) {
      await _failedEntry(error, generation);
      rethrow;
    }
  }

  void _prepareNearbyServices(OfflineBleTransport transport) {
    final service = _transfers = TrackTransferService(transport, _repository);
    _transferSubscription = service.events.listen((event) {
      if (_disposed || !identical(_transfers, service)) return;
      if (event.importedTrack != null) unawaited(_library.refresh());
      if (event.phase == TrackTransferPhase.cancelled &&
          event.cleanupUncertain) {
        _errorMessage = 'File transfer cancelled on this phone. Transfer cleanup is unconfirmed.';
      } else if (event.error != null) {
        _errorMessage = 'Nearby file transfer did not finish. Import the same file manually.';
      }
      _emit();
    });
    _backup = BackupHostController(
      transport: transport,
      participantId: _participantId!,
    )..addListener(_emit);
    _nearbySubscription = transport.nearbyStatus.listen((status) {
      if (_disposed || !identical(_offline, transport)) return;
      if (status.state != NearbyState.backupRosterStale ||
          _nearbyStatus?.recoveryMessage == null) {
        _nearbyStatus = status;
      }
      _emit();
    });
  }

  // Starts listening to a new ride connection, online or Bluetooth.
  void _attachTransport(RideTransport transport) {
    final generation = ++_sessionGeneration;
    _transport = transport;
    transport.availability.addListener(_emit);
    _library.groupActive = true;
    _labels.clear();
    _invalidateApply();
    _driftCheck?.cancel();
    _driftCheck = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _reconcile(),
    );
    _connectionStatus = RideConnectionStatus.connecting;
    _hasFreshSnapshot = false;
    _needsSnapshotResync = true;
    _snapshot = null;
    _inviteCode = null;
    _nearbyInvitePayload = null;
    _lastAppliedSequence = null;
    _lastAppliedEpoch = null;
    _rideSubscription = transport.events.listen(
      (event) => _handleRideEvent(event, generation),
      onError: (Object error, StackTrace stack) {
        if (generation == _sessionGeneration) {
          _errorMessage = _friendlyError(error);
          _emit();
        }
      },
    );
    _emit();
  }

  // All news from the ride arrives here.
  void _handleRideEvent(RideEvent event, int generation) {
    if (_disposed || generation != _sessionGeneration) return;
    switch (event) {
      case RideSnapshotEvent(:final snapshot, :final effectiveAtRoomMs):
        _acceptSnapshot(
          snapshot,
          generation,
          authoritative: true,
          effectiveAtRoomMs: effectiveAtRoomMs,
        );
        break;
      case RideTrackAvailabilityEvent(:final snapshot):
        _acceptSnapshot(snapshot, generation, authoritative: false);
        break;
      case RideConnectionEvent(:final status, :final sessionId):
        if (sessionId != null &&
            _snapshot != null &&
            sessionId != _snapshot!.sessionId) {
          return;
        }
        _connectionStatus = status;
        if (status == RideConnectionStatus.disconnected ||
            status == RideConnectionStatus.connecting) {
          _hasFreshSnapshot = false;
          _needsSnapshotResync = true;
          _invalidateApply();
        } else if (status == RideConnectionStatus.connected) {
          if (_hasFreshSnapshot && _snapshot != null) {
            _reconcile();
          }
        } else if (status == RideConnectionStatus.roomClosed) {
          _errorMessage = 'The host ended this ride.';
          _hasFreshSnapshot = false;
          unawaited(_closeActiveRide(preserveMessage: true));
        }
        _emit();
        break;
      case RideRoomEndedEvent(:final sessionId, :final hostId, :final epoch):
        final current = _snapshot;
        if (_offline != null &&
            current?.mode == RideMode.nearby &&
            current?.sessionId == sessionId &&
            current?.epoch == epoch &&
            current?.hostId == hostId &&
            hostId != _participantId) {
          _errorMessage = 'The host ended this ride.';
          _hasFreshSnapshot = false;
          unawaited(_closeActiveRide(preserveMessage: true));
        }
        break;
      case RideCommandEvent(:final command):
        _acceptCommand(command, generation);
        break;
      case RideHostChangedEvent(
        :final hostId,
        :final epoch,
        :final backupHostId,
      ):
        final prior = _snapshot;
        if (prior != null && epoch >= prior.epoch) {
          if (epoch > prior.epoch) {
            _hasFreshSnapshot = false;
            _invalidateApply();
          }
          _snapshot = RideSnapshot(
            sessionId: prior.sessionId,
            mode: prior.mode,
            hostId: hostId,
            backupHostId: backupHostId,
            epoch: epoch,
            sequence: prior.sequence,
            queue: prior.queue,
            currentTrackId: prior.currentTrackId,
            positionMs: prior.positionMs,
            isPlaying: prior.isPlaying,
            participantIds: prior.participantIds,
            readyTrackIndexes: prior.readyTrackIndexes,
            trackTransfers: prior.trackTransfers,
          );
        }
        _emit();
        break;
      case RideParticipantEvent():
        break;
      case RideTransferReadinessEvent():
        break;
      case NearbyTrackControlEvent():
        // TrackTransferService owns authenticated nearby control messages.
        break;
    }
  }

  // Saves the newest picture of the ride. Older ones are ignored.
  void _acceptSnapshot(
    RideSnapshot snapshot,
    int generation, {
    required bool authoritative,
    int? effectiveAtRoomMs,
  }) {
    if (generation != _sessionGeneration || _disposed) return;
    final current = _snapshot;
    if (current != null &&
        (snapshot.sessionId != current.sessionId ||
            snapshot.epoch < current.epoch ||
            snapshot.sequence < current.sequence)) {
      return;
    }
    if (snapshot.queue.any((track) => track.durationMs <= 0)) {
      _hasFreshSnapshot = false;
      _invalidateApply();
      _setError(
        'The shared queue contains a track with no known duration. The host must select a timed track.',
      );
      return;
    }
    if (!authoritative) {
      // Never replace the playhead or invalidate a native operation when
      // only the roster/readiness matrix has changed.
      if (current == null ||
          current.epoch != snapshot.epoch ||
          current.sequence != snapshot.sequence) {
        return;
      }
      _snapshot = current.withAvailability(snapshot);
    } else {
      final changed =
          current == null ||
          current.epoch != snapshot.epoch ||
          current.sequence != snapshot.sequence ||
          current.currentTrackId != snapshot.currentTrackId ||
          current.isPlaying != snapshot.isPlaying;
      if (changed) _invalidateApply();
      _snapshot = snapshot;
      _anchor = effectiveAtRoomMs ?? _roomTimeMs();
      _hasFreshSnapshot = true;
      if (changed) _audioHandler.setQueue(snapshot.queue);
      _reconcile();
    }
    for (final id in snapshot.participantIds) {
      riderName(id);
    }
    _emit();
  }

  void _invalidateApply() {
    ++_audioApplyRevision;
    _applying = null;
    _needsSnapshotResync = true;
    _engine.cancelScheduledActions();
    if (_checkingOutput) {
      _checkingOutput = false;
      unawaited(_engine.pause().catchError((Object _) {}));
    }
  }

  // Where should the song be at this moment?
  int _positionAt(RideSnapshot snapshot, int duration, int at) {
    final advancing = snapshot.isPlaying ? math.max(0, at - _anchor) : 0;
    final position = snapshot.positionMs + advancing;
    return math.min(position, duration);
  }

  // Compares this phone with the group. If the song is wrong, or more than a quarter
  // of a second off, it starts _applyTimeline to fix it. Also runs every 2 seconds.
  void _reconcile() {
    final snapshot = _snapshot;
    if (_disposed ||
        !_timelineConnected ||
        snapshot == null ||
        _applying != null ||
        _checkingOutput ||
        _engine.blocked) {
      return;
    }
    final remote = snapshot.currentTrack;
    if (remote == null || remote.durationMs <= 0) return;
    final expected = _positionAt(snapshot, remote.durationMs, _roomTimeMs());
    if (snapshot.isPlaying &&
        expected >= remote.durationMs &&
        _roomTimeMs() >= _anchor) {
      _snapshot = snapshot.withPlayback(
        playing: false,
        position: remote.durationMs,
      );
      _invalidateApply();
      _emit();
    }
    final target = _snapshot!;
    final timeline = (
      _sessionGeneration,
      target.epoch,
      target.sequence,
      remote.sha256,
    );
    if (_completedTimeline == timeline ||
        (_playingTimeline == timeline && _engine.completed)) {
      _completedTimeline = timeline;
      _lastAppliedEpoch = target.epoch;
      _lastAppliedSequence = target.sequence;
      _needsSnapshotResync = false;
      _syncMessage = target.isPlaying
          ? 'This phone reached the end of the track.'
          : null;
      return;
    }
    final actual = _engine.currentState;
    final applied =
        !_needsSnapshotResync &&
        _lastAppliedSequence == target.sequence &&
        _lastAppliedEpoch == target.epoch &&
        _engine.currentTrack?.sha256 == remote.sha256;
    if (applied &&
        (actual.isBuffering ||
            (actual.isPlaying == target.isPlaying &&
                (actual.positionMs - expected).abs() <= _allowedDriftMs))) {
      return;
    }
    final revision = ++_audioApplyRevision;
    _applying = revision;
    unawaited(_applyTimeline(target, remote, _anchor, revision));
  }

  // Makes the player match the ride: check the file, load it, then start or pause at
  // the right moment. current() is asked after every wait, because a newer command
  // may have arrived in the meantime.
  Future<void> _applyTimeline(
    RideSnapshot target,
    TrackInfo remote,
    int anchor,
    int revision,
  ) async {
    bool current() =>
        !_disposed &&
        _audioApplyRevision == revision &&
        _timelineConnected &&
        !_engine.blocked &&
        _snapshot?.epoch == target.epoch &&
        _snapshot?.sequence == target.sequence;
    try {
      final local = _localTrackFor(remote);
      if (local == null ||
          !(await _repository.verifiedHashes([local]))
              .contains(remote.sha256)) {
        if (!current()) return;
        if (_engine.currentState.isPlaying) await _engine.pause();
        if (!current()) return;
        _needsSnapshotResync = true;
        _syncMessage =
            'Import the exact current track while parked to join playback.';
        return;
      }
      if (!current()) return;
      final changingTrack = _engine.currentTrack?.sha256 != remote.sha256;
      if (changingTrack && _engine.currentState.isPlaying) {
        await _waitUntil(anchor);
        if (!current()) return;
      }
      if (changingTrack) await _engine.load(local);
      if (!current()) return;
      final duration = remote.durationMs;
      // The desired position stays anchored to room time during hashing,
      // decoding and native seeks. playAt compensates for any further lateness.
      final position =
          target.positionMs +
          (target.isPlaying ? math.max<int>(0, _roomTimeMs() - anchor) : 0);
      final play = target.isPlaying && position < duration;
      if (play) {
        final timeline = (
          _sessionGeneration,
          target.epoch,
          target.sequence,
          remote.sha256,
        );
        if (_completedTimeline == timeline ||
            (_playingTimeline == timeline && _engine.completed)) {
          return;
        }
        final localEnd = _engine.currentState.durationMs;
        if (localEnd != null && localEnd > 0 && position >= localEnd) {
          _completedTimeline = timeline;
          await _engine.pause();
          return;
        }
        await _engine.playAt(
          target.positionMs,
          anchor,
          restartCompleted: _playingTimeline != timeline,
        );
        if (!current()) return;
        _playingTimeline = timeline;
        await _engine.waitForPlayback(acceptCompletion: true);
      } else {
        await _waitUntil(anchor);
        if (!current()) return;
        await _engine.pause();
        if (!current()) return;
        await _engine.seekTo(math.min(position, duration));
      }
      if (!current()) return;
      final actual = _engine.currentState;
      if (actual.isPlaying != play ||
          actual.isBuffering ||
          _engine.currentTrack?.sha256 != remote.sha256 ||
          (actual.positionMs - _positionAt(_snapshot!, duration, _roomTimeMs()))
                  .abs() >
              _allowedDriftMs) {
        throw StateError('The player has not reached the group timeline yet.');
      }
      _lastAppliedEpoch = target.epoch;
      _lastAppliedSequence = target.sequence;
      _needsSnapshotResync = false;
      _syncMessage = null;
    } on Object {
      if (!current()) return;
      _needsSnapshotResync = true;
      _syncMessage = 'Local playback is out of sync. Retrying while connected.';
    } finally {
      if (_applying == revision) {
        _applying = null;
        _emit();
      }
    }
  }

  Future<void> _waitUntil(int anchor) async {
    final remaining = anchor - _roomTimeMs();
    if (remaining > 0) {
      await Future<void>.delayed(Duration(milliseconds: remaining));
    }
  }

  void _acceptCommand(PlaybackCommand command, int generation) {
    final current = _snapshot;
    if (generation != _sessionGeneration ||
        current == null ||
        !current.acceptsCommand(command) ||
        command.epoch != current.epoch) {
      return;
    }
    final trackId = command.trackId ?? current.currentTrackId;
    if (current.trackById(trackId) == null) return;
    final playing =
        command.isPlaying ??
        switch (command.action) {
          PlaybackAction.play => true,
          PlaybackAction.pause => false,
          PlaybackAction.seek || PlaybackAction.next => current.isPlaying,
        };
    _acceptSnapshot(
      current.withPlayback(
        nextSequence: command.sequence,
        trackId: trackId,
        position: command.positionMs ?? current.positionMs,
        playing: playing,
      ),
      generation,
      authoritative: true,
      effectiveAtRoomMs: command.executeAtRoomMs,
    );
  }

  Future<void> checkOutput() async {
    if (_disposed || _checkingOutput || _engine.interrupted) return;
    final generation = _sessionGeneration;
    await _engine.refreshOutput();
    if (_disposed ||
        _engine.interrupted ||
        _checkingOutput ||
        generation != _sessionGeneration) {
      return;
    }
    _engine.confirmOutput();
    _audioBlocked = false;
    final target = _snapshot;
    if (target == null || !stateControlsConnected || target.isPlaying) {
      _reconcile();
      _emit();
      return;
    }
    final track = _localTrackFor(target.currentTrack);
    if (track == null || _roomTimeMs() < _anchor) {
      _setError(
        'Wait for the current file and a paused ride before checking audio.',
      );
      return;
    }
    _invalidateApply();
    final revision = _audioApplyRevision;
    _checkingOutput = true;
    _errorMessage = null;
    _emit();
    try {
      await _verifyCurrentTrack(target);
      if (revision != _audioApplyRevision) return;
      if (_engine.currentTrack?.sha256 != track.sha256) {
        await _engine.load(track);
      }
      if (revision != _audioApplyRevision) return;
      await _engine.playNow(0);
      if (revision != _audioApplyRevision) return;
      await _engine.waitForPlayback();
      await Future<void>.delayed(const Duration(seconds: 3));
    } on Object {
      if (revision == _audioApplyRevision) {
        _setError(
          'Could not play the local sample. Check your earphones and file.',
        );
      }
    } finally {
      if (revision == _audioApplyRevision) {
        _checkingOutput = false;
        _needsSnapshotResync = true;
        await _engine.pause().catchError((Object _) {});
        if (revision == _audioApplyRevision) {
          _reconcile();
          _emit();
        }
      }
    }
  }

  Future<void> start() async {
    final current = _snapshot;
    if (current == null || !state.canStart) {
      throw StateError(
        'Check all riders, audio output and the connection before starting.',
      );
    }
    final generation = _sessionGeneration;
    if (!await submitPlaybackAction(PlaybackAction.play)) {
      throw StateError(_errorMessage ?? 'The group did not accept this start.');
    }
    bool started() =>
        generation == _sessionGeneration &&
        _snapshot?.epoch == current.epoch &&
        (_snapshot?.sequence ?? 0) > current.sequence &&
        state.canOpenPlayer;
    if (!started()) {
      await events
          .firstWhere(
            (_) =>
                started() ||
                generation != _sessionGeneration ||
                !_timelineConnected ||
                ((_snapshot?.sequence ?? 0) > current.sequence &&
                    _snapshot?.isPlaying != true),
          )
          .timeout(const Duration(seconds: 10), onTimeout: () => state);
    }
    if (!started()) {
      throw StateError(
        'Playback is unconfirmed. Check the current ride status while parked.',
      );
    }
  }

  Future<void> removeQueueTrack(String id) async {
    final current = _snapshot;
    if (current == null ||
        !stateControlsConnected ||
        current.hostId != _participantId ||
        current.isPlaying ||
        current.currentTrackId == id ||
        _roomTimeMs() < _anchor ||
        !current.queue.any((track) => track.id == id)) {
      throw StateError(
        'Pause and check the queue before removing a later track.',
      );
    }
    final online = _online;
    if (online != null) {
      await online.removeQueueTrack(current.epoch, current.sequence, id);
    } else {
      await _offline!.removeQueueTrack(current.epoch, current.sequence, id);
    }
  }

  Future<void> endRide() async {
    if (!isActive) return;
    final online = _online;
    final offline = _offline;
    if (_snapshot?.hostId != _participantId) {
      throw StateError('Only the current host can end the ride.');
    }
    try {
      if (online != null) {
        await online.endRide();
      } else if (offline != null) {
        await offline.endRoom();
      }
      await _closeActiveRide();
    } on Object catch (error) {
      _setError(_friendlyError(error));
      rethrow;
    }
  }

  Future<void> leave() async {
    if (!isActive) return;
    await _closeActiveRide();
  }

  // Every play, pause, seek and next button ends up here, also on the lock screen.
  // Alone, the music changes right away. In a ride we only ask, and the music changes
  // when the command comes back for everyone (_acceptCommand).
  Future<bool> submitPlaybackAction(
    PlaybackAction action, {
    int? positionMs,
  }) async {
    if (_disposed) return false;
    if (_transport == null && !_closingRide) {
      await _library.submitLocalPlaybackAction(action, positionMs: positionMs);
      return true;
    }
    final current = _snapshot;
    final transport = _transport;
    final generation = _sessionGeneration;
    if (current == null || transport == null || !stateControlsConnected) {
      _setError('Music continues; group controls are reconnecting.');
      return false;
    }
    final track = current.currentTrack;
    if (track == null || current.queue.any((track) => track.durationMs <= 0)) {
      _setError(
        'Choose a local track with a known duration before group playback.',
      );
      return false;
    }
    if (action == PlaybackAction.seek &&
        (positionMs == null || positionMs < 0)) {
      throw ArgumentError.value(positionMs, 'positionMs');
    }
    if (action == PlaybackAction.play) {
      if (!current.everyoneReady(track.id)) {
        _setError('Waiting for every rider to have this exact track.');
        return false;
      }
      try {
        await _verifyCurrentTrack(current);
      } on Object catch (error) {
        if (_disposed || generation != _sessionGeneration) return false;
        _setError(_friendlyError(error));
        return false;
      }
      if (_disposed || generation != _sessionGeneration) return false;
    }
    if (action == PlaybackAction.next) {
      final nextTrack = current.nextTrack;
      if (current.queue.length < 2 || nextTrack == null) return false;
      if (!current.everyoneReady(nextTrack.id)) {
        _setError('The next track waits until every rider has the same file.');
        return false;
      }
    }
    // Even for Next, send the song we saw. If another rider already skipped
    // it, the host or server can reject this request instead of skipping twice.
    final command = PlaybackCommand(
      sessionId: current.sessionId,
      epoch: current.epoch,
      sequence: current.sequence + 1,
      actorId: _participantId!,
      action: action,
      trackId: track.id,
      positionMs: action == PlaybackAction.next ? null : positionMs,
      executeAtRoomMs: _roomTimeMs() + 700,
    );
    _errorMessage = null;
    _emit();
    try {
      await transport.send(command);
      return generation == _sessionGeneration;
    } on Object catch (error) {
      if (_disposed || generation != _sessionGeneration) return false;
      if (_connectionStatus == RideConnectionStatus.disconnected) {
        _setError('Music continues; group controls are reconnecting.');
      } else {
        _setError(_friendlyError(error));
      }
      return false;
    }
  }

  Future<void> setLocalVolume(double value) async {
    if (_disposed) return;
    _localVolume = value.clamp(0.0, 1.0);
    _emit();
    await _library.setLocalVolume(_localVolume);
  }

  Future<List<TrackInfo>> importLocalTracks() async {
    final generation = _sessionGeneration;
    _errorMessage = null;
    try {
      final result = await _library.importFiles();
      if (result.failed.isNotEmpty &&
          !_disposed &&
          generation == _sessionGeneration) {
        _setError(result.failed.join('\n'));
      }
      return result.tracks;
    } on Object catch (error) {
      if (!_disposed && generation == _sessionGeneration) {
        _setError(_friendlyError(error));
      }
      return const [];
    }
  }

  Future<void> removeLocalCopy(String id) async {
    if (_disposed || _closingRide) return;
    try {
      if (_transport != null) {
        final current = _snapshot;
        final generation = _sessionGeneration;
        bool parked() =>
            generation == _sessionGeneration &&
            stateControlsConnected &&
            _snapshot?.isPlaying == false &&
            !_checkingOutput &&
            _anchor <= _roomTimeMs();
        if (current == null || !parked()) return;
        // During a ride allow deletion only after rechecking that the
        // private copy is really unusable. Always retain a healthy file.
        final remote = current.queue
            .where((track) => track.sha256 == id)
            .firstOrNull;
        if (remote == null ||
            (await _repository.verifiedHashes([remote])).contains(id) ||
            !parked()) {
          throw StateError(
            'The file or ride status changed. Check the library while parked.',
          );
        }
        if (_engine.currentTrack?.sha256 == id) {
          _invalidateApply();
          await _engine.clear();
        }
        if (!parked()) return;
        await _repository.deleteTrack(id);
        await _library.refresh();
      } else {
        await _library.deleteTrack(id);
      }
      _errorMessage = null;
      _emit();
    } on Object catch (error) {
      _setError(_friendlyError(error));
    }
  }

  Future<void> playLocalTrack(String trackId) async {
    if (_disposed || _transport != null || _closingRide) return;
    try {
      final audio = _engine.currentState;
      if (trackId == audio.trackId) {
        await submitPlaybackAction(
          audio.isPlaying ? PlaybackAction.pause : PlaybackAction.play,
        );
      } else {
        await _library.playTrack(trackId);
      }
    } on Object catch (error) {
      _setError(_friendlyError(error));
    }
  }

  Future<void> offerTrack(String trackId, Iterable<String> recipientIds) async {
    final service = _transfers;
    final offline = _offline;
    final current = _snapshot;
    final generation = _sessionGeneration;
    if (service == null ||
        offline == null ||
        current == null ||
        current.isPlaying ||
        !stateControlsConnected) {
      _setError(
        'Nearby file sharing is available while the ride is paused and parked.',
      );
      return;
    }
    final direct = state.directNearbyPeerIds.toSet();
    final recipients = recipientIds.toSet();
    if (recipients.isEmpty || !direct.containsAll(recipients)) {
      _setError('Nearby files can only go to directly connected riders.');
      return;
    }
    _errorMessage = null;
    _syncMessage = 'Waiting for the rider to accept the file.';
    _emit();
    try {
      await service.offer(trackId, recipients);
      if (_disposed ||
          generation != _sessionGeneration ||
          !identical(_transfers, service)) {
        return;
      }
      _syncMessage = null;
    } on Object catch (error) {
      if (_disposed ||
          generation != _sessionGeneration ||
          !identical(_transfers, service)) {
        return;
      }
      _syncMessage = null;
      _setError(_friendlyError(error));
    }
    _emit();
  }

  Future<void> acceptIncomingOffer(String offerId) async {
    final service = _transfers;
    if (service == null) return;
    final generation = _sessionGeneration;
    try {
      await service.receive(offerId);
      await _library.refresh();
      if (_disposed ||
          generation != _sessionGeneration ||
          !identical(_transfers, service)) {
        return;
      }
      _errorMessage = null;
    } on TrackTransferCancelled {
      return;
    } on Object catch (error) {
      if (_disposed ||
          generation != _sessionGeneration ||
          !identical(_transfers, service)) {
        return;
      }
      _setError(_friendlyError(error));
    }
    _emit();
  }

  Future<void> cancelIncomingOffer(String id) async {
    final service = _transfers;
    if (service == null) return;
    final confirmed = await service.cancel(id);
    if (_disposed || _transfers != service) return;
    _setError(
      confirmed ? 'File transfer cancelled.' : 'File transfer cancelled on this phone. Transfer cleanup is unconfirmed.',
    );
  }

  Future<void> declineIncomingOffer(String offerId) async {
    final service = _transfers;
    if (service == null) return;
    final generation = _sessionGeneration;
    try {
      await service.decline(offerId);
    } on Object catch (error) {
      if (_disposed ||
          generation != _sessionGeneration ||
          !identical(_transfers, service)) {
        return;
      }
      _setError(_friendlyError(error));
    }
    if (_disposed ||
        generation != _sessionGeneration ||
        !identical(_transfers, service)) {
      return;
    }
    _emit();
  }

  Future<void> _verifyCurrentTrack(RideSnapshot snapshot) async {
    final remote = snapshot.currentTrack;
    final local = _localTrackFor(remote);
    if (remote == null ||
        local == null ||
        !(await _repository.verifiedHashes([local])).contains(remote.sha256)) {
      throw StateError(
        'Import the exact current track while parked before starting.',
      );
    }
  }

  TrackInfo? _localTrackFor(TrackInfo? remote) {
    if (remote == null) return null;
    return _library.tracks
        .where(
          (track) => track.sha256 == remote.sha256 && track.localPath != null,
        )
        .firstOrNull;
  }

  int _roomTimeMs() => switch (_transport) {
    OnlineRideTransport online => online.roomTimeMs(),
    OfflineBleTransport offline => offline.roomTimeMs(),
    _ => DateTime.now().millisecondsSinceEpoch,
  };

  void _onLibraryChanged() {
    if (_disposed) return;
    final snapshot = _snapshot;
    if (snapshot != null && _timelineConnected && _needsSnapshotResync) {
      _reconcile();
    }
    _emit();
  }

  void _setError(String message) {
    if (_disposed) return;
    _errorMessage = message;
    _emit();
  }

  // Turns an error for programmers into a sentence for riders.
  String _friendlyError(Object error) {
    if (error is FormatException) return error.message;
    if (error is NearbyConnectionException) {
      return switch (error.reason) {
        NearbyState.permissionDenied =>
          'Bluetooth permission is needed for a nearby ride.',
        NearbyState.bluetoothDisabled =>
          'Turn on Bluetooth while parked to join nearby.',
        NearbyState.discoveryTimeout => 'No nearby host was found. Check the private invite and retry while parked.',
        NearbyState.connectionFailed => 'A nearby host was found but the connection failed. Keep the phones close and retry while parked.',
        NearbyState.hostLost =>
          'The nearby host is unavailable. Local music continues.',
        _ => 'Nearby connection could not be started. Try again while parked.',
      };
    }
    if (error is OnlineRoomException) {
      return switch (error.code) {
        'departure_limit' => 'Reconnect to your private server and relaunch to finish earlier online departures.',
        'queue_busy' =>
          'The queue or playhead changed. Pause and retry while parked.',
        'invalid_invite' => 'That online invite code is invalid or expired.',
        'room_full' => 'This ride has reached its rider limit.',
        'invalid_backup_claim' => 'The backup claim does not match this ride.',
        'track_not_ready' =>
          'Every rider needs the exact track before playback.',
        _ => 'The online ride could not connect. Check the private server and invite code.',
      };
    }
    final text = error.toString();
    if (error is StateError || error is ArgumentError) {
      return text.replaceFirst(
        RegExp(r'^(Bad state: |Invalid argument(.*?): )'),
        '',
      );
    }
    return 'Ride action could not be completed. Check the connection and try again.';
  }

  Future<void> _failedEntry(Object error, int generation) async {
    if (generation != _sessionGeneration) return;
    final message = _friendlyError(error);
    await _closeActiveRide(preserveMessage: true);
    _errorMessage = message;
    _emit();
  }

  Future<void> _closeActiveRide({bool preserveMessage = false}) async {
    if (_closingRide) return;
    _closingRide = true;
    ++_sessionGeneration;
    ++_audioApplyRevision;
    _driftCheck?.cancel();
    _invalidateApply();
    final transport = _transport;
    final online = _online;
    final offline = _offline;
    offline?.beginDeparture();
    final transfers = _transfers;
    final backup = _backup;
    transport?.availability.removeListener(_emit);
    _transport = null;
    _online = null;
    _offline = null;
    _transfers = null;
    _backup = null;
    _snapshot = null;
    _nearbyStatus = null;
    _participantId = null;
    _inviteCode = null;
    _nearbyInvitePayload = null;
    _connectionStatus = RideConnectionStatus.disconnected;
    _hasFreshSnapshot = false;
    _needsSnapshotResync = true;
    _lastAppliedSequence = null;
    _lastAppliedEpoch = null;
    _syncMessage = null;
    if (!preserveMessage) _errorMessage = null;

    final rideSub = _rideSubscription;
    final nearbySub = _nearbySubscription;
    _emit();
    final transferSub = _transferSubscription;
    _rideSubscription = null;
    _nearbySubscription = null;
    _transferSubscription = null;
    try {
      await rideSub?.cancel();
      await nearbySub?.cancel();
      await transferSub?.cancel();
      backup?.removeListener(_emit);
      backup?.dispose();
      await transfers?.dispose();
    } finally {
      try {
        if (online != null) {
          try {
            await online.leave();
          } finally {
            await online.dispose();
          }
        } else if (offline != null) {
          await offline.dispose();
        } else {
          await transport?.disconnect();
        }
      } on Object {
        _errorMessage = online != null
            ? 'Left on this phone. Online departure is unconfirmed and will be retried at launch.'
            : 'Left on this phone. Nearby disconnection could not be confirmed.';
      } finally {
        final warnings = [
          ?_errorMessage,
          ?offline?.departureWarning,
          if (transfers?.cleanupUncertain == true) 'File transfer cleanup is unconfirmed. You have left on this phone.',
        ];
        _errorMessage = warnings.isEmpty ? null : warnings.join(' ');
        _library.groupActive = false;
        _audioHandler.setQueue(_library.tracks);
        _closingRide = false;
        _emit();
      }
    }
  }

  String _opaqueId(String prefix) {
    final random = math.Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return '${prefix}_${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  // Tells the screens to redraw.
  void _emit() {
    if (_disposed || _events.isClosed) return;
    final next = _buildState();
    _events.add(next);
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_sessionGeneration;
    _driftCheck?.cancel();
    _invalidateApply();
    _engine.groupActive = null;
    _library.removeListener(_onLibraryChanged);
    unawaited(_audioSubscription?.cancel());
    unawaited(_events.close());
    final backup = _backup;
    backup?.removeListener(_emit);
    backup?.dispose();
    _offline?.beginDeparture();
    unawaited(_transfers?.dispose());
    unawaited(_rideSubscription?.cancel());
    unawaited(_nearbySubscription?.cancel());
    unawaited(_transferSubscription?.cancel());
    final online = _online;
    final offline = _offline;
    if (online != null) {
      unawaited(online.dispose().catchError((Object _) {}));
    } else if (offline != null) {
      unawaited(offline.dispose());
    }
    super.dispose();
  }
}
