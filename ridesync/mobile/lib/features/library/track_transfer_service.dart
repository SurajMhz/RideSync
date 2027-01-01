// Offers and receives missing songs in a Bluetooth ride. RideController creates it
// and the lobby shows the offers.
//
// The two phones first talk over Bluetooth, in this order: offer, accept, begin,
// verify, channel. Then LocalFileTransfer moves the file. The receiver checks the
// fingerprint, saves the song and answers "stored".

import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/models/ride_snapshot.dart';
import '../../core/models/track_info.dart';
import '../../core/transport/local_file_transfer.dart';
import '../../core/transport/nearby_identity.dart';
import '../../core/transport/offline_ble_transport.dart';
import '../../core/transport/ride_transport.dart';
import '../ride_lobby/track_readiness.dart';
import 'track_repository.dart';

enum TrackTransferPhase {
  offered,
  accepted,
  declined,
  completed,
  failed,
  cancelled,
}

class TrackTransferOffer {
  const TrackTransferOffer({
    required this.id,
    required this.senderId,
    required this.recipientId,
    required this.track,
    required this.extension,
  });

  final String id, senderId, recipientId, extension;
  final TrackInfo track;
}

class TrackTransferEvent {
  const TrackTransferEvent(
    this.offer,
    this.phase, {
    this.importedTrack,
    this.error,
    this.cleanupUncertain = false,
  });

  final TrackTransferOffer offer;
  final TrackTransferPhase phase;
  final TrackInfo? importedTrack;
  final Object? error;
  final bool cleanupUncertain;
}

class TrackTransferCancelled implements Exception {}

// One song on its way to one rider. A Completer is a promise: other code waits for
// it, and _handleControl fulfils it when the right message arrives.
class _Transfer {
  _Transfer(this.offer, this.peer, this.binding, this.generation);
  final TrackTransferOffer offer;
  final String peer;
  final Object binding;
  final int generation;
  final result = Completer<TrackTransferPhase>();
  final signal = Completer<void>();
  final code = Completer<String?>();
  final channel = Completer<void>();
  Timer? timer;
  Future<void>? nativeCleanup;
  Completer<bool>? stagingCleanup;
  TrackTransferPhase phase = TrackTransferPhase.offered;
  bool started = false;
  bool get active => !result.isCompleted;
}

/// Bind once to the active nearby ride. The lobby shows incoming offer events
/// and calls receive or decline after the rider has reviewed the offer.
class TrackTransferService {
  TrackTransferService(
    this._ride, [
    this._repository = const TrackRepository(),
    this._files = const LocalFileTransfer(),
  ]) {
    _subscription = _ride.events.listen(_handleRideEvent);
  }

  final OfflineBleTransport _ride;
  final TrackRepository _repository;
  final LocalFileTransfer _files;
  final _events = StreamController<TrackTransferEvent>.broadcast();
  final _transfers = <String, _Transfer>{};
  late final StreamSubscription<RideEvent> _subscription;
  Future<void> _outbound = Future.value();
  _Transfer? _native;
  bool _disposed = false;
  bool _cleanupUncertain = false;
  final _peerCancellations = <Future<void>>{};
  final _cancellations =
      <
        String,
        ({_Transfer transfer, Completer<bool> receipt, Future<bool> result})
      >{};
  bool get cleanupUncertain => _cleanupUncertain;
  TrackTransferOffer? get receivingOffer {
    final t = _native;
    return t != null && t.active && t.offer.recipientId == _ride.participantId
        ? t.offer
        : null;
  }

  bool get receivingBytes => receivingOffer != null && _native!.started;

  static const _offerTimeout = Duration(minutes: 1);
  // Up to seven recipients share a single native sender. The active
  // deadline starts at "begin", independently of waiting for that slot.
  static const _queuedTimeout = Duration(minutes: 36);
  static const _acceptedTimeout = Duration(minutes: 5);
  static const _maxPendingOffers = 14;
  static const _formats = {'mp3', 'aac', 'm4a', 'wav'};
  static final _hash = RegExp(r'^[a-f0-9]{64}$');

  Stream<TrackTransferEvent> get events => _events.stream;
  List<TrackTransferOffer> get incomingOffers => [
    for (final transfer in _transfers.values)
      if (transfer.offer.recipientId == _ride.participantId &&
          transfer.phase == TrackTransferPhase.offered &&
          _hasCurrentLink(transfer))
        transfer.offer,
  ];

  TrackReadiness? get readiness {
    final snapshot = _ride.currentSnapshot;
    return snapshot == null ? null : TrackReadiness(snapshot);
  }

  Future<Map<String, TrackTransferPhase>> offer(
    String trackId,
    Iterable<String> participantIds,
  ) async {
    final initial = _parked();
    final generation = _ride.trackTransferGeneration;
    final self = _ride.participantId!;
    final recipients = participantIds.toSet();
    if (recipients.isEmpty ||
        !recipients.every((id) => _ride.trackPeerBinding(id) != null)) {
      throw ArgumentError('Choose directly connected nearby recipients');
    }
    final track = (await _repository.listTracks())
        .where((item) => item.id == trackId)
        .firstOrNull;
    if (track == null ||
        !(await _repository.verifiedHashes([track])).contains(track.sha256)) {
      throw StateError('The selected local file is unavailable');
    }
    final snapshot = _parked();
    if (snapshot.sessionId != initial.sessionId ||
        snapshot.epoch != initial.epoch ||
        generation != _ride.trackTransferGeneration ||
        !recipients.every((id) => _ride.trackPeerBinding(id) != null)) {
      throw StateError('The nearby room changed');
    }
    if (_transfers.length + recipients.length > _maxPendingOffers ||
        _transfers.values.any(
          (item) =>
              item.offer.senderId == self &&
              recipients.contains(item.offer.recipientId) &&
              item.offer.track.sha256 == track.sha256,
        )) {
      throw StateError('Wait for the pending file offers to finish');
    }
    final path = track.localPath!;
    final extension = path.split('.').last;
    final metadata = TrackInfo.fromJson(track.toJson());
    final offers = [
      for (final recipient in recipients)
        _newTransfer(
          TrackTransferOffer(
            id: nearbyNonce(),
            senderId: self,
            recipientId: recipient,
            track: metadata,
            extension: extension,
          ),
        ),
    ];
    return Map.fromEntries(
      await Future.wait(
        offers.map((transfer) async {
          final offer = transfer.offer;
          try {
            await _control(transfer, 'offer', {
              'track': metadata.toJson(),
              'extension': extension,
            });
            await transfer.signal.future;
            if (transfer.active) {
              _outbound = _outbound.then((_) => _send(transfer, File(path)));
            }
          } catch (error) {
            _finish(transfer, TrackTransferPhase.failed, error: error);
          }
          return MapEntry(offer.recipientId, await transfer.result.future);
        }),
      ),
    );
  }

  /// Calling this is the recipient's explicit consent. Use a private cache or
  /// temporary directory owned by the app for [destinationDirectory].
  Future<TrackInfo> receive(
    String offerId, [
    Directory? destinationDirectory,
  ]) async {
    _parked();
    final transfer = _incoming(offerId);
    if (_native != null) {
      throw StateError('A nearby file transfer is already active');
    }
    _native = transfer;
    final offer = transfer.offer;
    Directory? staging;
    final cleanup = transfer.stagingCleanup = Completer<bool>();
    try {
      _markAccepted(transfer);
      final destination = destinationDirectory ?? await getTemporaryDirectory();
      _requireActive(transfer);
      staging = await _repository.createReceiveStaging(destination);
      _requireActive(transfer);
      await _control(transfer, 'accept');
      await transfer.signal.future;
      _requireActive(transfer);
      final file = File('${staging.path}/audio.${offer.extension}');
      await _files.receiveFile(
        offerId: offer.id,
        stagingFile: file,
        size: offer.track.fileSizeBytes,
        verifyPeer: (code) => _verify(transfer, code),
        waitForPeerChannel: () => _waitForChannel(transfer),
      );
      _requireActive(transfer);
      final imported = await _repository.importReceivedFile(
        file,
        extension: offer.extension,
        expected: offer.track,
        isActive: () => _isActive(transfer),
      );
      _finish(transfer, TrackTransferPhase.completed, track: imported);
      await _notify(transfer, 'stored');
      return imported;
    } catch (error) {
      if (transfer.phase == TrackTransferPhase.cancelled) {
        throw TrackTransferCancelled();
      }
      if (transfer.active) {
        _finish(transfer, TrackTransferPhase.failed, error: error);
        await _notify(transfer, 'failed');
      }
      rethrow;
    } finally {
      try {
        if (staging != null) await staging.delete(recursive: true);
        cleanup.complete(true);
      } on Object {
        cleanup.complete(false);
        _cleanupUncertain = true;
        rethrow;
      } finally {
        if (_native == transfer) _native = null;
      }
    }
  }

  Future<void> decline(String offerId) async {
    final transfer = _incoming(offerId);
    _finish(transfer, TrackTransferPhase.declined);
    await _control(transfer, 'decline');
  }

  Future<bool> cancel(String offerId) {
    final existing = _cancellations[offerId];
    if (existing != null) return existing.result;
    final transfer = _transfers[offerId];
    if (transfer == null) return Future.value(false);
    final receipt = Completer<bool>();
    _finish(transfer, TrackTransferPhase.cancelled);
    final result = _confirmCancellation(transfer, receipt);
    _cancellations[offerId] = (
      transfer: transfer,
      receipt: receipt,
      result: result,
    );
    return result;
  }

  Future<bool> _confirmCancellation(
    _Transfer transfer,
    Completer<bool> receipt,
  ) async {
    try {
      final results = await Future.wait<bool>([
        Future.sync(() => _control(transfer, 'cancel')).then((_) => true),
        receipt.future,
        _cleanupConfirmed(transfer),
      ], eagerError: true).timeout(const Duration(seconds: 2));
      final confirmed = results.every((ok) => ok);
      if (!confirmed) _cleanupUncertain = true;
      return confirmed;
    } on Object {
      _cleanupUncertain = true;
      return false;
    } finally {
      _cancellations.remove(transfer.offer.id);
    }
  }

  _Transfer _incoming(String id) {
    final transfer = _transfers[id];
    if (transfer == null ||
        transfer.phase != TrackTransferPhase.offered ||
        transfer.offer.recipientId != _ride.participantId ||
        !_hasCurrentLink(transfer)) {
      throw StateError('The incoming offer is no longer available');
    }
    return transfer;
  }

  Future<void> _send(_Transfer transfer, File file) async {
    if (!transfer.active) return;
    try {
      _requireActive(transfer);
      if (_native != null) {
        throw StateError('A nearby file transfer is already active');
      }
      _native = transfer;
      transfer.started = true;
      _deadline(transfer, _acceptedTimeout);
      await _control(transfer, 'begin');
      _requireActive(transfer);
      final offer = transfer.offer;
      await _files.sendFile(
        offerId: offer.id,
        file: file,
        size: offer.track.fileSizeBytes,
        verifyPeer: (code) => _verify(transfer, code),
        waitForPeerChannel: () => _waitForChannel(transfer),
      );
      // SDK delivery finishes before receiver-side validation and publication.
      await transfer.result.future;
    } catch (error) {
      if (transfer.active) {
        _finish(transfer, TrackTransferPhase.failed, error: error);
        await _notify(transfer, 'failed');
      }
    } finally {
      if (_native == transfer) _native = null;
    }
  }

  Future<String> _verify(_Transfer transfer, String code) async {
    _requireActive(transfer);
    await _control(transfer, 'verify', {'code': code});
    final peer = await transfer.code.future;
    _requireActive(transfer);
    return peer!;
  }

  Future<void> _waitForChannel(_Transfer transfer) async {
    _requireActive(transfer);
    await _control(transfer, 'channel');
    await transfer.channel.future;
    _requireActive(transfer);
  }

  RideSnapshot _parked() {
    final snapshot = _ride.currentSnapshot;
    if (_disposed ||
        snapshot == null ||
        snapshot.isPlaying ||
        _ride.participantId == null ||
        !snapshot.participantIds.contains(_ride.participantId)) {
      throw StateError('File sharing requires a paused nearby ride');
    }
    return snapshot;
  }

  bool _hasCurrentLink(_Transfer transfer) =>
      transfer.generation == _ride.trackTransferGeneration &&
      identical(_ride.trackPeerBinding(transfer.peer), transfer.binding);

  bool _isActive(_Transfer transfer) =>
      !_disposed &&
      transfer.active &&
      _ride.currentSnapshot?.isPlaying == false &&
      _hasCurrentLink(transfer);

  void _requireActive(_Transfer transfer) {
    if (!_isActive(transfer)) {
      throw StateError('The nearby transfer was interrupted');
    }
  }

  Future<void> _control(
    _Transfer transfer,
    String kind, [
    Map<String, Object?> details = const {},
  ]) {
    if (!_hasCurrentLink(transfer)) {
      throw StateError('The direct nearby link changed');
    }
    return _ride.sendTrackControl(transfer.peer, {
      'kind': kind,
      'id': transfer.offer.id,
      ...details,
    });
  }

  Future<void> _notify(_Transfer transfer, String kind) async {
    try {
      await _control(transfer, kind);
    } catch (_) {
      // Departed peers time out or receive the room's departure event.
    }
  }

  _Transfer _newTransfer(TrackTransferOffer offer) {
    final peer = offer.senderId == _ride.participantId
        ? offer.recipientId
        : offer.senderId;
    final binding = _ride.trackPeerBinding(peer);
    if (binding == null) throw StateError('The direct nearby link changed');
    final transfer = _transfers[offer.id] = _Transfer(
      offer,
      peer,
      binding,
      _ride.trackTransferGeneration,
    );
    _deadline(transfer, _offerTimeout);
    _events.add(TrackTransferEvent(offer, TrackTransferPhase.offered));
    return transfer;
  }

  void _deadline(_Transfer transfer, Duration duration) {
    transfer.timer?.cancel();
    transfer.timer = Timer(duration, () {
      _finish(
        transfer,
        TrackTransferPhase.failed,
        error: TimeoutException('Nearby file transfer expired', duration),
      );
      unawaited(_notify(transfer, 'failed'));
    });
  }

  void _markAccepted(_Transfer transfer) {
    transfer.phase = TrackTransferPhase.accepted;
    _deadline(transfer, _queuedTimeout);
    _setReadiness(transfer, TrackTransferStatus.transferring);
    _events.add(TrackTransferEvent(transfer.offer, transfer.phase));
  }

  void _setReadiness(_Transfer transfer, TrackTransferStatus? value) {
    if (transfer.generation != _ride.trackTransferGeneration ||
        (value != null && !_hasCurrentLink(transfer))) {
      return;
    }
    final offer = transfer.offer;
    if (value != TrackTransferStatus.transferring &&
        _transfers.values.any(
          (other) =>
              other.phase == TrackTransferPhase.accepted &&
              _hasCurrentLink(other) &&
              other.offer.recipientId == offer.recipientId &&
              other.offer.track.sha256 == offer.track.sha256,
        )) {
      return;
    }
    _ride.setTrackTransferStatus(
      offer.recipientId,
      offer.track.sha256,
      value,
      generation: transfer.generation,
    );
  }

  // The one place where a transfer ends, whatever the reason.
  void _finish(
    _Transfer transfer,
    TrackTransferPhase phase, {
    TrackInfo? track,
    Object? error,
    bool cleanupUncertain = false,
  }) {
    if (!transfer.active) return;
    final previous = transfer.phase;
    transfer.phase = phase;
    transfer.timer?.cancel();
    _transfers.remove(transfer.offer.id);
    if (phase == TrackTransferPhase.declined ||
        previous == TrackTransferPhase.accepted) {
      _setReadiness(
        transfer,
        phase == TrackTransferPhase.declined
            ? TrackTransferStatus.declined
            : null,
      );
    }
    transfer.result.complete(phase);
    if (!transfer.signal.isCompleted) transfer.signal.complete();
    if (!transfer.code.isCompleted) transfer.code.complete(null);
    if (!transfer.channel.isCompleted) transfer.channel.complete();
    if (_native == transfer &&
        transfer.started &&
        phase != TrackTransferPhase.completed) {
      // Both SDKs acknowledge dispatch while payload I/O can still be unwinding.
      cleanupUncertain = true;
      transfer.nativeCleanup = _files
          .cancel(transfer.offer.id)
          .timeout(const Duration(seconds: 2))
          .catchError((Object _) {});
    }
    if (cleanupUncertain) _cleanupUncertain = true;
    _events.add(
      TrackTransferEvent(
        transfer.offer,
        phase,
        importedTrack: track,
        error: error,
        cleanupUncertain: cleanupUncertain,
      ),
    );
  }

  void _cancelAll({bool obsoleteOnly = false}) {
    for (final transfer in _transfers.values.toList()) {
      if (!obsoleteOnly || !_hasCurrentLink(transfer)) {
        _finish(
          transfer,
          TrackTransferPhase.cancelled,
          cleanupUncertain: transfer.phase == TrackTransferPhase.accepted,
        );
      }
    }
  }

  void _handleRideEvent(RideEvent event) {
    if (_disposed && event is! NearbyTrackControlEvent) return;
    switch (event) {
      case RideParticipantEvent(joined: false):
      case RideConnectionEvent(status: final status)
          when status != RideConnectionStatus.connected:
      case RideHostChangedEvent():
        _cancelAll(obsoleteOnly: true);
      case RideRoomEndedEvent():
        _cancelAll();
      case RideSnapshotEvent():
      case RideCommandEvent():
        _cancelAll(obsoleteOnly: _ride.currentSnapshot?.isPlaying != true);
      case NearbyTrackControlEvent(
        :final senderId,
        :final binding,
        :final message,
      ):
        if (identical(_ride.trackPeerBinding(senderId), binding)) {
          _handleControl(senderId, message);
        }
      default:
        break;
    }
  }

  // Handles the messages from the other phone.
  void _handleControl(String sender, Map<String, Object?> message) {
    final id = message['id'];
    if (id is! String || !validNearbyKey(id)) return;
    if (message['kind'] == 'cancelled' ||
        message['kind'] == 'cancelUnconfirmed') {
      final waiting = _cancellations[id];
      if (waiting != null &&
          waiting.transfer.peer == sender &&
          _hasCurrentLink(waiting.transfer) &&
          !waiting.receipt.isCompleted) {
        waiting.receipt.complete(
          message['kind'] == 'cancelled' && message['cleanup'] == true,
        );
      }
      return;
    }
    if (_disposed) return;
    final transfer = _transfers[id];
    if (transfer != null &&
        (transfer.peer != sender || !_hasCurrentLink(transfer))) {
      return;
    }
    switch (message['kind']) {
      case 'offer':
        if (transfer != null || _transfers.length >= _maxPendingOffers) return;
        try {
          _parked();
          final track = TrackInfo.fromJson(
            message['track'] as Map<String, Object?>,
          );
          final extension = message['extension'];
          if (extension is! String ||
              !_formats.contains(extension) ||
              !_hash.hasMatch(track.sha256) ||
              track.id != track.sha256 ||
              track.fileSizeBytes <= 0 ||
              track.durationMs < 0) {
            return;
          }
          if (_transfers.values.any(
            (item) =>
                item.offer.senderId == sender &&
                item.offer.track.sha256 == track.sha256,
          )) {
            return;
          }
          _newTransfer(
            TrackTransferOffer(
              id: id,
              senderId: sender,
              recipientId: _ride.participantId!,
              track: track,
              extension: extension,
            ),
          );
        } on StateError {
          return;
        } on TypeError {
          return;
        }
      case 'accept':
        if (transfer != null &&
            transfer.offer.senderId == _ride.participantId &&
            transfer.phase == TrackTransferPhase.offered) {
          _markAccepted(transfer);
          transfer.signal.complete();
        }
      case 'decline':
        if (transfer != null &&
            transfer.offer.senderId == _ride.participantId &&
            transfer.phase == TrackTransferPhase.offered) {
          _finish(transfer, TrackTransferPhase.declined);
        }
      case 'begin':
        if (transfer != null &&
            transfer == _native &&
            transfer.offer.recipientId == _ride.participantId &&
            !transfer.signal.isCompleted) {
          transfer.started = true;
          _deadline(transfer, _acceptedTimeout);
          _events.add(TrackTransferEvent(transfer.offer, transfer.phase));
          transfer.signal.complete();
        }
      case 'verify':
        final code = message['code'];
        if (transfer != null &&
            transfer == _native &&
            transfer.started &&
            !transfer.code.isCompleted &&
            code is String &&
            code.length <= 64) {
          transfer.code.complete(code);
        }
      case 'channel':
        if (transfer != null &&
            transfer == _native &&
            transfer.started &&
            transfer.code.isCompleted &&
            !transfer.channel.isCompleted) {
          transfer.channel.complete();
        }
      case 'stored':
        if (transfer != null &&
            transfer == _native &&
            transfer.started &&
            transfer.offer.senderId == _ride.participantId) {
          _finish(transfer, TrackTransferPhase.completed);
        }
      case 'failed':
        if (transfer != null) {
          _finish(
            transfer,
            TrackTransferPhase.failed,
            error: StateError(
              'Nearby transfer did not finish. Import the same file manually.',
            ),
          );
        }
      case 'cancel':
        if (transfer != null) {
          _finish(transfer, TrackTransferPhase.cancelled);
          // Departure waits for local cleanup only. The receipt to the
          // cancelling phone has its own deadline and does not change
          // whether this phone's temporary file was removed.
          final cleanup = _peerCleanup(transfer);
          _peerCancellations.add(cleanup);
          unawaited(
            cleanup.whenComplete(() => _peerCancellations.remove(cleanup)),
          );
          unawaited(_acknowledgeCancel(transfer, cleanup));
        }
    }
  }

  Future<bool> _cleanupConfirmed(_Transfer transfer) async {
    if (transfer.nativeCleanup != null) {
      // Native completion only acknowledges dispatch. A staging deletion
      // alone cannot establish that the SDK has stopped writing.
      await transfer.nativeCleanup;
      return false;
    }
    final cleanup = transfer.stagingCleanup;
    return cleanup == null ||
        await cleanup.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => false,
        );
  }

  Future<bool> _peerCleanup(_Transfer transfer) async {
    try {
      return await _cleanupConfirmed(transfer);
    } on Object {
      // A failed cleanup has the same outcome as an expired cleanup deadline.
      return false;
    }
  }

  Future<void> _acknowledgeCancel(
    _Transfer transfer,
    Future<bool> cleanup,
  ) async {
    final confirmed = await cleanup;
    if (!confirmed) {
      _cleanupUncertain = true;
      // Native cancellation already reported uncertainty synchronously.
      // A queued receive can fail staging cleanup after the offer disappears.
      if (!_disposed && transfer.nativeCleanup == null) {
        _events.add(
          TrackTransferEvent(
            transfer.offer,
            TrackTransferPhase.cancelled,
            cleanupUncertain: true,
          ),
        );
      }
    }
    try {
      await _control(transfer, confirmed ? 'cancelled' : 'cancelUnconfirmed', {
        'cleanup': confirmed,
      }).timeout(const Duration(seconds: 2));
    } on Object {
      // The cancelling phone treats a missing receipt as unconfirmed.
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final pending = {..._transfers.keys, ..._cancellations.keys};
    // Peer-cancelled offers have already left _transfers. Keep their cleanup
    // in the same departure budget as locally initiated cancellations.
    await Future.wait<void>([
      ..._peerCancellations,
      for (final id in pending) cancel(id).then<void>((_) {}),
    ]).timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        _cleanupUncertain = true;
        return <void>[];
      },
    );
    await _subscription.cancel();
    await _events.close();
  }
}
