// Who has which song. The group can only play a song when everyone has it.
// TrackReadiness answers questions for the screens. LocalTrackAvailability checks
// the files on this phone and reports them through the active transport.

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../core/models/ride_snapshot.dart';
import '../library/track_repository.dart';

enum TrackReadinessState { ready, checking, missing, transferring, declined }

/// Room availability and transfer progress come from the authority.
class TrackReadiness {
  const TrackReadiness(this.snapshot, {this.isChecking});

  final RideSnapshot snapshot;

  /// The authority reports an unfinished file check as an empty list, the same
  /// as a missing track. RideController.isCheckingTrack tells them apart.
  final bool Function(String participantId, String sha256)? isChecking;

  TrackReadinessState? status(String participantId, String trackId) {
    final index = snapshot.queue.indexWhere((item) => item.id == trackId);
    if (index < 0 || !snapshot.participantIds.contains(participantId)) {
      return null;
    }
    if (snapshot.isTrackReady(participantId, trackId)) {
      return TrackReadinessState.ready;
    }
    return switch (snapshot.trackTransfers[participantId]?[index]) {
      TrackTransferStatus.transferring => TrackReadinessState.transferring,
      TrackTransferStatus.declined => TrackReadinessState.declined,
      null =>
        isChecking?.call(participantId, snapshot.queue[index].sha256) == true
            ? TrackReadinessState.checking
            : TrackReadinessState.missing,
    };
  }

  bool everyoneReady(String trackId) => snapshot.everyoneReady(trackId);
}

class _AvailabilityUpdate {
  bool active = false;
  bool revoked = false;
  bool published = false;
  Set<String>? verified;
  // Last finished scan. Unlike [verified], a read failure does not clear it.
  Set<String>? scanned;
  Timer? retry;
}

/// Retry revocation before scanning or reporting new hashes. Each revision
/// owns its retry timer, and a superseded scan can never publish.
/// Listeners hear when a scan finishes, which may cause no room update.
class LocalTrackAvailability extends ChangeNotifier {
  LocalTrackAvailability([this._repository = const TrackRepository()]);

  final TrackRepository _repository;
  StreamSubscription<void>? _subscription;
  Object? _scope;
  RideSnapshot? _snapshot;
  String? _participant;
  FutureOr<void> Function(Set<String>)? _publish;
  List<String> _hashes = const [];
  _AvailabilityUpdate? _update;

  void observe(
    RideSnapshot snapshot,
    Object scope,
    String participant,
    FutureOr<void> Function(Set<String>) publish,
  ) {
    final hashes = snapshot.queue.map((track) => track.sha256).toSet().toList()
      ..sort();
    final changed =
        !identical(scope, _scope) ||
        participant != _participant ||
        snapshot.sessionId != _snapshot?.sessionId ||
        snapshot.epoch != _snapshot?.epoch ||
        hashes.join(',') != _hashes.join(',');
    _snapshot = snapshot;
    _scope = scope;
    _participant = participant;
    _hashes = hashes;
    _publish = publish;
    _subscription ??= _repository.changes.listen((_) => _refresh());
    if (changed) {
      _refresh();
    } else {
      final update = _update;
      if (update != null && update.published && !_matches(update.verified!)) {
        _retry(update);
      }
    }
  }

  /// True until a scan rules this file out. Files it found stay true while the
  /// authority confirms them, so ask only about tracks that are not ready.
  bool isChecking(String sha256) {
    final update = _update;
    return update != null && (update.scanned?.contains(sha256) ?? true);
  }

  bool _matches(Set<String> desired) {
    final snapshot = _snapshot!;
    final reported = {
      for (final (index, track) in snapshot.queue.indexed)
        if (snapshot.readyTrackIndexes[_participant]?.contains(index) ?? false)
          track.sha256,
    };
    return reported.length == desired.length && reported.containsAll(desired);
  }

  void _refresh() {
    _update?.retry?.cancel();
    final update = _update = _AvailabilityUpdate();
    unawaited(_attempt(update));
  }

  void _retry(_AvailabilityUpdate update) {
    if (_update != update || update.retry != null) return;
    update.retry = Timer(const Duration(seconds: 2), () {
      update.retry = null;
      unawaited(_attempt(update));
    });
  }

  // 1. say "I have nothing", 2. check the files, 3. report what is really there.
  // If a step fails, the timer in _retry tries again from that step.
  Future<void> _attempt(_AvailabilityUpdate update) async {
    if (_update != update || update.active) return;
    update.active = true;
    try {
      if (!update.revoked) {
        await _publish!({});
        if (_update != update) return;
        update.revoked = true;
      }
      var retryRead = false;
      final verified = update.verified ??= await _repository.verifiedHashes(
        _snapshot!.queue,
        onReadFailure: () => retryRead = true,
      );
      if (_update != update) return;
      if (!identical(update.scanned, verified)) {
        update.scanned = verified;
        notifyListeners();
      }
      if (!update.published || !_matches(verified)) {
        await _publish!(verified);
        if (_update != update) return;
        update.published = true;
      }
      if (retryRead) {
        update.verified = null;
        update.published = false;
      }
      if (retryRead || !_matches(verified)) _retry(update);
    } catch (_) {
      // Keep the same revision and resume at its first unconfirmed step.
      _retry(update);
    } finally {
      update.active = false;
    }
  }

  void reset() {
    _update?.retry?.cancel();
    _update = null;
    final subscription = _subscription;
    if (subscription != null) unawaited(subscription.cancel());
    _subscription = null;
    _snapshot = null;
    _scope = null;
    _participant = null;
    _publish = null;
  }
}
