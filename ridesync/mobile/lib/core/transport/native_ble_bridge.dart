// Logs riders in over Bluetooth, so strangers cannot join or pretend to be the
// host. The radio itself is handled by RideBlePlugin (Kotlin on Android, Swift on
// iOS). OfflineBleTransport sits on top and runs the ride.
//
// The login (_authenticate) is a conversation of four messages:
// hello      rider -> host   my name and public key
// challenge  host -> rider   signed, proves "I am the host from your invite"
// proof      rider -> host   signed, proves "I really own that public key"
// welcome    host -> rider   you are in
// Both sides then share a new secret key. Every later message carries a tag made
// with it and a counter, so nobody can change or repeat a message.
// The "roster" is the list of known riders. The host copies it to the backup
// phone, so that phone knows whom to trust if it takes over.
// test/nearby_login_test.dart checks the login.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as alg;
import 'package:flutter/services.dart';

import 'nearby_identity.dart';

typedef BleJson = Map<String, Object?>;

// What the Bluetooth link is doing. The names match the texts sent by the plugins.
enum NearbyState {
  discovering,
  advertising,
  peerFound,
  peerConnected,
  peerLost,
  hostLost,
  hostHeartbeat,
  permissionDenied,
  bluetoothDisabled,
  radioRestored,
  discoveryTimeout,
  connectionFailed,
  parkedForegroundRecovery,
  staleSuccessor,
  backupRosterCurrent,
  backupRosterStale,
  enrollmentWaitingForBackup,
  authenticationFailed,
  unavailable,
}

class NearbyStatus {
  const NearbyStatus(this.state, [this.peerId, this.recovering = false]);
  final NearbyState state;
  final String? peerId;
  final bool recovering;
  String? get recoveryMessage => switch (state) {
    NearbyState.bluetoothDisabled =>
      'Turn Bluetooth back on while parked, then retry discovery.',
    NearbyState.permissionDenied =>
      'Allow Bluetooth and nearby access in Settings, then retry while parked.',
    NearbyState.unavailable =>
      'Bluetooth is unavailable. Check both phones and retry while parked.',
    NearbyState.discoveryTimeout =>
      'No host found. Open RideSync on both phones and retry while parked.',
    NearbyState.connectionFailed => 'A host was found but the connection failed. Keep the phones close and retry while parked.',
    NearbyState.authenticationFailed =>
      'The nearby identity could not be verified. Check the private invite.',
    NearbyState.staleSuccessor => 'The backup is behind this phone. Leave locally and start a new ride while parked.',
    NearbyState.parkedForegroundRecovery => 'When safely parked, open RideSync on both phones and retry nearby discovery.',
    NearbyState.backupRosterStale || NearbyState.enrollmentWaitingForBackup => 'When safely parked, reconnect the primary and backup to synchronize the rider roster, or start a new nearby ride.',
    _ => null,
  };
}

// Makes a tag from a message and a secret key. Without the key nobody can make the
// right tag, so a changed message is noticed.
String _mac(String key, List<Object?> parts) => base64Url.encode(
  Hmac(
    sha256,
    base64Url.decode(key),
  ).convert(utf8.encode(jsonEncode(parts))).bytes,
);

// One connected phone. It is only a rider after "admitted" becomes true.
class _Link {
  final nonce = nearbyNonce();
  final int opened;
  _Link(this.opened) : lastSeen = opened;
  String? actor, key, publicKey;
  alg.SimpleKeyPair? ephemeral;
  List<Object?>? transcript;
  int tx = 0, rx = 0, pending = 0;
  bool admitted = false, snapshotReady = false, closing = false;
  int lastSeen;
  Future<void> input = Future.value();
  int rosterRevision = 0;
  ({int revision, bool sealed})? expectedRosterAck;
  int? sealedRosterRevision;
  bool rosterCurrent = false;
  final rosterPins = <String, String>{};
}

class _Enrollment {
  _Enrollment(this.actor, this.publicKey, this.signature);

  final String actor, publicKey, signature;
  final replicated = Completer<void>();
}

/// Both native endpoints require an encrypted GATT subscription and encrypted
/// writes. Only this layer promotes a physical link to a ride participant.
class NativeBleBridge {
  NativeBleBridge(this.connection, {required this.host}) {
    _pins[invite.primary.actor] = invite.primary.publicKey;
    final backup = invite.backup;
    if (backup != null) _pins[backup.actor] = backup.publicKey;
  }
  // A channel lets Dart talk to the Kotlin or Swift side. _methods sends orders,
  // _events brings back what happened.
  static const _methods = MethodChannel('com.ridesync/ble');
  static const _events = EventChannel('com.ridesync/ble/events');
  static NativeBleBridge? _owner;

  final NearbyRideConnection connection;
  NearbyInvite get invite => connection.invite;
  bool host;
  final _links = <String, _Link>{};
  // The public key we expect from each rider. A different key is refused.
  final _pins = <String, String>{};
  final _enrollments = <String, _Enrollment>{};
  final _enrollmentOrder = <_Enrollment>[];
  bool _requiresRosterAck = false;
  final _verifiedEnrollments = <MapEntry<String, String>>[];
  int? _committedRoster;
  int? get committedRoster => _committedRoster;
  void Function(String actor)? onRosterSealed;
  bool recoveryAdvertiser = false;

  bool commitBackupRoster(int revision) {
    if (!isDesignatedBackup ||
        revision < (committedRoster ?? 0) ||
        revision > _verifiedEnrollments.length) {
      return false;
    }
    _committedRoster = revision;
    return true;
  }

  void admitReplicatedRoster(int revision) {
    if (!host || revision < 0 || revision > _replicatedRevision) return;
    for (final entry in _enrollmentOrder.take(revision)) {
      if (!entry.replicated.isCompleted) entry.replicated.complete();
    }
  }

  // The retired primary advertises a reconciliation endpoint for the pinned
  // backup only. The transport remains fenced from every host operation.
  void configureRetiredPrimary(int floor, {required bool advertise}) {
    if (connection.participantId != invite.primary.actor ||
        !invite.generatedHere) {
      throw StateError('Only the retired primary can reconcile a handoff');
    }
    recoveryAdvertiser = advertise;
    host = advertise;
    authorityEpoch = advertise ? 1 : 2;
    _predecessorSequence = advertise ? 0 : floor;
    _candidateEpoch = _signedBaseSequence = null;
    _radioHint = null;
    _searchBoth = false;
  }

  int _replicatedRevision = 0;
  late alg.SimpleKeyPair _signing;
  late String _publicKey;
  String? _radioHint;
  int authorityEpoch = 1;
  bool _searchBoth = false;
  bool _rejectedCandidate = false;
  int? _candidateEpoch;
  int get candidateEpoch => _handshakeEpoch;
  int get _handshakeEpoch => _candidateEpoch ?? authorityEpoch;
  int _predecessorSequence = 0;
  int? _signedBaseSequence;
  int? get signedBaseSequence => _signedBaseSequence;

  NearbyIdentity get authority =>
      _handshakeEpoch == 1 ? invite.primary : invite.backup!;

  bool get isDesignatedBackup =>
      !host &&
      authorityEpoch == 1 &&
      connection.participantId == invite.backup?.actor;
  bool get backupRosterCurrent => isDesignatedBackup && committedRoster != null;
  // A new link replays its own provisional seal. Only an authenticated
  // delegation grant can replace the roster used for promotion.
  int? get sealedRoster {
    if (host) return confirmedRoster ? _replicatedRevision : null;
    final link = _links.values.firstOrNull;
    return link?.rosterCurrent == true ? link?.sealedRosterRevision : null;
  }

  void setDelegationActive(bool active) {
    _requiresRosterAck = active;
    if (!active) {
      for (final entry in _enrollmentOrder) {
        if (!entry.replicated.isCompleted) entry.replicated.complete();
      }
    }
  }

  bool get confirmedRoster =>
      host &&
      authorityEpoch == 1 &&
      _replicatedRevision == _enrollmentOrder.length &&
      _links.values.any(
        (link) =>
            link.admitted &&
            link.actor == invite.backup?.actor &&
            link.sealedRosterRevision == _replicatedRevision,
      );

  void prepareRecovery(int sequence) {
    if (host ||
        authorityEpoch != 1 ||
        invite.backup == null ||
        connection.participantId == invite.backup!.actor) {
      return;
    }
    _searchBoth = true;
    _signedBaseSequence = null;
    _predecessorSequence = sequence;
    _radioHint = null;
  }

  void selectSuccessor(int baseSequence, {required bool promote}) {
    final backup = invite.backup;
    if (backup == null ||
        authorityEpoch != 1 ||
        baseSequence < 0 ||
        (promote != (connection.participantId == backup.actor)) ||
        (promote && (_publicKey != backup.publicKey || !backupRosterCurrent))) {
      throw StateError('Invalid authority transition');
    }
    // A follower out of range cannot infer promotion. Search both service
    // UUIDs until the signed challenge identifies a current authority. A
    // retired primary can only rejoin the backup, never reclaim its role.
    _searchBoth = !promote && connection.participantId != invite.primary.actor;
    if (!_searchBoth) authorityEpoch = 2;
    _candidateEpoch = null;
    _predecessorSequence = baseSequence;
    _signedBaseSequence = null;
    host = promote;
    if (promote) {
      _pins.removeWhere(
        (actor, _) => actor != invite.primary.actor && actor != backup.actor,
      );
      _pins.addEntries(_verifiedEnrollments.take(committedRoster!));
    }
    _radioHint = null;
  }

  String _run = '';
  final _watch = Stopwatch()..start();
  StreamSubscription<dynamic>? _subscription;
  Timer? _timer;
  Completer<void>? _leaving;

  late void Function(NearbyStatus status) onStatus;
  late void Function(String actor, BleJson message) onMessage;

  Iterable<String> get actors =>
      _links.values.where((l) => l.admitted).map((l) => l.actor!);

  Object? bindingFor(String actor) => _links.values
      .where((l) => l.admitted && !l.closing && l.actor == actor)
      .firstOrNull;

  Future<void> start() async {
    if (_owner != null && _owner != this) {
      throw StateError('Another nearby ride is active');
    }
    if (host && authorityEpoch == 1 && !invite.generatedHere) {
      throw const FormatException('Invalid nearby credential');
    }
    _owner = this;
    _run = nearbyNonce();
    final generation = _run;
    _candidateEpoch = null;
    final hint = _radioHint;
    _radioHint = null; // A failed attempt cannot renew a cached address.
    _links.clear();
    final signing = await nearbySigningKey(
      connection.sessionId,
      connection.participantId,
    );
    final publicKey = base64Url.encode(
      (await signing.extractPublicKey()).bytes,
    );
    if (_run != generation || _owner != this) return;
    if ((host &&
            (authority.actor != connection.participantId ||
                authority.publicKey != publicKey)) ||
        (_pins[connection.participantId] != null &&
            _pins[connection.participantId] != publicKey)) {
      throw StateError('This phone does not own the pinned rider identity');
    }
    _signing = signing;
    _publicKey = publicKey;
    _subscription ??= _events.receiveBroadcastStream().listen(
      _event,
      onError: (Object e) =>
          onStatus(const NearbyStatus(NearbyState.unavailable)),
    );
    _timer ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      for (final entry in _links.entries.toList()) {
        final link = entry.value;
        final now = _watch.elapsedMilliseconds;
        final expired = link.admitted
            ? now - link.lastSeen >= 10000
            : host && now - link.opened > 30000;
        if (!link.closing && expired) {
          _drop(entry.key, close: true);
        }
      }
    });
    // The retired primary's checkpoint endpoint uses its own scope, which
    // only the designated backup scans. Following riders never select it.
    final recoveryScope = jsonEncode([
      connection.sessionId,
      'recovery',
      invite.primary.actor,
    ]);
    await _methods.invokeMethod<void>(host ? 'startHost' : 'joinHost', {
      'sessionId': connection.sessionId,
      'sessionSecret': connection.inviteSecret,
      'run': _run,
      if (_searchBoth && !_rejectedCandidate)
        'alternativeScope': jsonEncode([
          connection.sessionId,
          2,
          invite.backup!.actor,
        ])
      else if (isDesignatedBackup)
        'alternativeScope': recoveryScope,
      if (recoveryAdvertiser)
        'discoveryScope': recoveryScope
      else if (authorityEpoch > 1)
        'discoveryScope': jsonEncode([
          connection.sessionId,
          authorityEpoch,
          authority.actor,
        ]),
      'knownPeerId': ?hint,
    });
  }

  Future<void> stop() async {
    if (_owner != this) return;
    _timer?.cancel();
    _timer = null;
    final actor = actors.firstOrNull;
    if (!host && actor != null) {
      final ack = _leaving = Completer<void>();
      try {
        await send(actor, {'t': 'leave'}).timeout(const Duration(seconds: 2));
        await ack.future.timeout(const Duration(seconds: 2));
      } on Object {
        // Missing acknowledgements preserve the host's existing ID reservation.
      } finally {
        _leaving = null;
      }
    }
    _run = '';
    try {
      await _methods.invokeMethod<void>('stop');
    } finally {
      await _subscription?.cancel();
      _subscription = null;
      _links.clear();
      _pins.clear();
      _enrollments.clear();
      _enrollmentOrder.clear();
      _owner = null;
    }
  }

  Future<void> _dispatch(String peer, BleJson body) =>
      _methods.invokeMethod<void>('sendMessage', {
        'json': jsonEncode({'run': _run, 'peerId': peer, ...body}),
      });

  Future<void> send(String actor, BleJson data) {
    for (final entry in _links.entries) {
      if (entry.value.admitted &&
          !entry.value.closing &&
          entry.value.actor == actor) {
        final link = entry.value;
        final counter = ++link.tx;
        final body = jsonEncode(data);
        final peer = entry.key;
        return _wire(peer, {
          't': 'data',
          'n': counter,
          'body': body,
          'p': _tag(link, host, counter, body),
        }).catchError((Object error) {
          if (identical(link, _links[peer])) _drop(peer, close: true);
          throw error;
        });
      }
    }
    return Future.error(StateError('Peer disconnected'));
  }

  void evict(String actor) {
    final peer = _links.entries
        .where((e) => e.value.actor == actor && e.value.admitted)
        .firstOrNull;
    if (peer != null) _drop(peer.key, close: true);
  }

  Future<void> _wire(String peer, BleJson message) =>
      _dispatch(peer, {'data': jsonEncode(message)});

  bool _current(String peer, _Link link) =>
      identical(_links[peer], link) && !link.closing;

  void markSnapshotReady(String actor) {
    final entry = _links.entries
        .where((e) => e.value.admitted && e.value.actor == actor)
        .firstOrNull;
    if (entry == null || entry.value.closing || entry.value.snapshotReady) {
      return;
    }
    if (_searchBoth) {
      authorityEpoch = _handshakeEpoch;
      _candidateEpoch = null;
      _searchBoth = false;
      _rejectedCandidate = false;
    }
    entry.value.snapshotReady = true;
    unawaited(
      _dispatch(entry.key, {'ready': true}).then(
        (_) {
          if (_current(entry.key, entry.value)) {
            _radioHint = entry.key;
          }
        },
        onError: (Object _) {
          if (_current(entry.key, entry.value)) {
            _drop(entry.key, close: true);
          }
        },
      ),
    );
  }

  // Handles the messages of one phone strictly one after the other.
  void _queue(String peer, _Link link, Future<void> Function() action) {
    if (link.closing) return;
    if (++link.pending > 32) {
      _drop(peer, close: true);
      return;
    }
    link.input = link.input
        .then((_) async {
          if (_current(peer, link)) await action();
        })
        .catchError((Object _) {
          if (!_current(peer, link)) return;
          if (!host) _radioHint = null;
          onStatus(const NearbyStatus(NearbyState.authenticationFailed));
          _drop(peer, close: true);
        })
        .whenComplete(() {
          --link.pending;
        });
  }

  void _drop(String peer, {bool close = false, bool recovering = false}) {
    if (close && !host) {
      final link = _links[peer];
      if (link == null || link.closing) return;
      link.closing = true;
      _radioHint = null;
      // Native chooses whether to scan next. Wait for that event before Dart
      // schedules another attempt, so it does not cancel the fallback scan.
      unawaited(
        _dispatch(peer, {'close': true}).catchError((Object _) {
          if (identical(_links[peer], link)) _drop(peer);
        }),
      );
      return;
    }
    final link = _links.remove(peer);
    if (close) {
      unawaited(_dispatch(peer, {'close': true}).catchError((Object _) {}));
    }
    if (link != null) {
      onStatus(
        NearbyStatus(
          host ? NearbyState.peerLost : NearbyState.hostLost,
          link.admitted ? link.actor : null,
          recovering,
        ),
      );
    }
  }

  void _event(dynamic raw) {
    if (raw is! Map || raw['run'] != _run || _run.isEmpty) return;
    final peer = raw['peerId'] as String? ?? '';
    switch (raw['type']) {
      case 'permissionStateChanged':
        final state = NearbyState.values
            .where((s) => s.name == raw['state'])
            .firstOrNull;
        if (state == null) return;
        if (!host && state == NearbyState.authenticationFailed) {
          _radioHint = null;
        }
        if (state == NearbyState.discoveryTimeout ||
            state == NearbyState.connectionFailed ||
            state == NearbyState.parkedForegroundRecovery ||
            state == NearbyState.bluetoothDisabled ||
            state == NearbyState.permissionDenied ||
            state == NearbyState.unavailable) {
          if (host) {
            for (final id in _links.keys.toList()) {
              _drop(id);
            }
          } else {
            _radioHint = null;
            for (final id in _links.keys.toList()) {
              _drop(id, recovering: true);
            }
          }
        }
        onStatus(NearbyStatus(state));
      case 'peerFound':
        onStatus(NearbyStatus(NearbyState.peerFound, peer));
      case 'peerConnected':
        if (_links.containsKey(peer)) return;
        if (_links.length >= (host ? 7 : 1)) {
          _drop(peer, close: true);
          return;
        }
        final link = _links[peer] = _Link(_watch.elapsedMilliseconds);
        if (!host) {
          if (_searchBoth) {
            _candidateEpoch = raw['successor'] == true ? 2 : 1;
          }
          _queue(peer, link, () async {
            final ephemeral = await alg.X25519().newKeyPair();
            final x = base64Url.encode(
              (await ephemeral.extractPublicKey()).bytes,
            );
            if (!_current(peer, link)) return;
            link.ephemeral = ephemeral;
            await _wire(peer, {
              't': 'hello',
              'id': connection.participantId,
              'c': link.nonce,
              'x': x,
              'pk': _publicKey,
            });
          });
        }
      case 'peerDisconnected':
        if (raw['recovering'] == true) {
          _radioHint = null;
          if (_links[peer]?.snapshotReady == true) {
            _drop(peer, recovering: true);
          } else {
            _links.remove(peer);
          }
        } else {
          _drop(peer);
        }
      case 'messageReceived':
        final link = _links[peer];
        if (link == null) return;
        _queue(peer, link, () async {
          final m = jsonDecode(raw['json'] as String) as BleJson;
          if (link.admitted && m['t'] == 'data') {
            final n = m['n'] as int;
            final body = m['body'] as String;
            if (n != link.rx + 1 ||
                !_equal(_tag(link, !host, n, body), m['p'])) {
              throw const FormatException('Invalid link sequence or proof');
            }
            link.rx = n;
            final data = jsonDecode(body) as BleJson;
            if (host && data['t'] == 'leave') {
              // Presence ends on close. The identity stays pinned for rejoin.
              unawaited(
                send(link.actor!, {'t': 'left'}).catchError((Object _) {}),
              );
            } else if (!host && data['t'] == 'left') {
              if (_leaving?.isCompleted == false) _leaving!.complete();
            } else if (data['t'] == 'rosterAck') {
              _acknowledgeRoster(link, data);
            } else if (data['t'] == 'rosterEntry' ||
                data['t'] == 'rosterSeal' ||
                data['t'] == 'rosterCurrent') {
              await _receiveRoster(peer, link, data);
            } else {
              onMessage(link.actor!, data);
            }
          } else {
            await _authenticate(peer, link, m);
          }
          link.lastSeen = _watch.elapsedMilliseconds;
        });
    }
  }

  // Always compares every letter. Stopping at the first wrong one would take less
  // time, and that time could help an attacker guess the tag.
  static bool _equal(String expected, Object? actual) {
    if (actual is! String || expected.length != actual.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected.codeUnitAt(i) ^ actual.codeUnitAt(i);
    }
    return diff == 0;
  }

  List<Object?> _transcript(
    String rider,
    String riderKey,
    String clientNonce,
    String hostNonce,
    String clientX,
    String hostX,
    int base,
  ) => [
    'RideSync signed key exchange v2',
    connection.sessionId,
    invite.primary.actor,
    _handshakeEpoch - 1,
    base,
    authority.actor,
    authority.publicKey,
    _handshakeEpoch,
    rider,
    riderKey,
    clientNonce,
    hostNonce,
    clientX,
    hostX,
  ];

  Future<String> _signature(String role, List<Object?> transcript) async {
    final sig = await alg.Ed25519().sign(
      utf8.encode(jsonEncode([role, ...transcript])),
      keyPair: _signing,
    );
    return base64Url.encode(sig.bytes);
  }

  Future<void> _verify(
    String role,
    List<Object?> transcript,
    String key,
    Object? signature,
  ) async {
    if (signature is! String || signature.length != 88) {
      throw const FormatException('Invalid signature');
    }
    final bytes = base64Url.decode(signature);
    if (bytes.length != 64 || base64Url.encode(bytes) != signature) {
      throw const FormatException('Invalid signature encoding');
    }
    final valid = await alg.Ed25519().verify(
      utf8.encode(jsonEncode([role, ...transcript])),
      signature: alg.Signature(
        bytes,
        publicKey: alg.SimplePublicKey(
          base64Url.decode(key),
          type: alg.KeyPairType.ed25519,
        ),
      ),
    );
    if (!valid) throw const FormatException('Invalid authority or rider proof');
  }

  late final _inviteFingerprint = sha256
      .convert(utf8.encode(invite.payload))
      .toString();

  bool _recordsEnrollment(String actor) =>
      _handshakeEpoch == 1 &&
      invite.backup != null &&
      actor != invite.backup!.actor;

  List<Object?> _enrollmentProof(String actor, String key) => [
    'RideSync rider enrollment v1',
    _inviteFingerprint,
    actor,
    key,
  ];

  void _postRoster(_Link link, BleJson message) {
    unawaited(send(link.actor!, message).catchError((Object _) {}));
  }

  // Replay one entry at a time on a new backup link. The history can exceed
  // the size of a BLE frame or the number of simultaneously connected riders.
  void _sendNextRosterEntry(_Link link) {
    if (link.expectedRosterAck != null) return;
    final revision = link.rosterRevision;
    if (revision < _enrollmentOrder.length) {
      final entry = _enrollmentOrder[revision];
      link.expectedRosterAck = (revision: revision + 1, sealed: false);
      _postRoster(link, {
        't': 'rosterEntry',
        'revision': revision + 1,
        'id': entry.actor,
        'key': entry.publicKey,
        'signature': entry.signature,
      });
    } else if (link.sealedRosterRevision != revision) {
      link.expectedRosterAck = (revision: revision, sealed: true);
      _postRoster(link, {'t': 'rosterSeal', 'revision': revision});
    }
  }

  void _acknowledgeRoster(_Link link, BleJson message) {
    final expected = link.expectedRosterAck;
    if (!host ||
        authorityEpoch != 1 ||
        link.actor != invite.backup?.actor ||
        expected == null ||
        message['revision'] != expected.revision ||
        message['sealed'] != expected.sealed) {
      throw const FormatException('Unexpected backup roster acknowledgment');
    }
    link.expectedRosterAck = null;
    if (expected.sealed) {
      link.sealedRosterRevision = expected.revision;
      _replicatedRevision = expected.revision;
      if (!_requiresRosterAck) admitReplicatedRoster(_replicatedRevision);
      if (expected.revision == _enrollmentOrder.length) {
        _postRoster(link, {
          't': 'rosterCurrent',
          'revision': expected.revision,
        });
        onRosterSealed?.call(link.actor!);
      }
    } else {
      link.rosterRevision = expected.revision;
    }
    _sendNextRosterEntry(link);
  }

  Future<void> _receiveRoster(String peer, _Link link, BleJson message) async {
    if (!isDesignatedBackup || link.actor != invite.primary.actor) {
      throw const FormatException('Unexpected backup roster');
    }
    final revision = message['revision'] as int;
    switch (message['t']) {
      case 'rosterEntry':
        link.rosterCurrent = false;
        final actor = message['id'] as String;
        final key = message['key'] as String;
        if (revision != link.rosterRevision + 1 ||
            !validNearbyId(actor) ||
            !validNearbyKey(key) ||
            actor == connection.participantId ||
            actor == invite.primary.actor ||
            link.rosterPins.containsKey(actor) ||
            (_pins[actor] != null && _pins[actor] != key)) {
          throw const FormatException('Invalid rider in backup roster');
        }
        await _verify(
          'enrollment',
          _enrollmentProof(actor, key),
          key,
          message['signature'],
        );
        if (!_current(peer, link)) return;
        link.rosterPins[actor] = key;
        link.rosterRevision = revision;
        _postRoster(link, {
          't': 'rosterAck',
          'revision': revision,
          'sealed': false,
        });
      case 'rosterSeal':
        if (revision != link.rosterRevision ||
            revision == link.sealedRosterRevision ||
            _pins.keys.any(
              (actor) =>
                  actor != invite.primary.actor &&
                  actor != connection.participantId &&
                  link.rosterPins[actor] != _pins[actor],
            )) {
          throw const FormatException('Incomplete backup roster');
        }
        // Keep verified entries before acknowledging so an interrupted seal
        // can never erase an enrollment the primary has already released.
        final entries = link.rosterPins.entries.toList();
        for (var i = 0; i < entries.length; i++) {
          if (i < _verifiedEnrollments.length) {
            if (_verifiedEnrollments[i].key != entries[i].key ||
                _verifiedEnrollments[i].value != entries[i].value) {
              throw const FormatException('Roster history changed');
            }
          } else {
            _verifiedEnrollments.add(entries[i]);
          }
        }
        _pins.addAll(link.rosterPins);
        link.sealedRosterRevision = revision;
        _postRoster(link, {
          't': 'rosterAck',
          'revision': revision,
          'sealed': true,
        });
      case 'rosterCurrent':
        if (revision != link.rosterRevision ||
            revision != link.sealedRosterRevision) {
          throw const FormatException('Unacknowledged backup roster');
        }
        link.rosterCurrent = true;
    }
  }

  Future<bool> _registerRider(String peer, _Link link, BleJson message) async {
    final actor = link.actor!;
    if (!_recordsEnrollment(actor)) return true;
    var entry = _enrollments[actor];
    if (entry == null) {
      final key = link.publicKey!;
      final signature = message['enrollment'] as String;
      await _verify('enrollment', _enrollmentProof(actor, key), key, signature);
      if (!_current(peer, link)) return false;
      entry = _enrollments[actor] = _Enrollment(actor, key, signature);
      _enrollmentOrder.add(entry);
      _pins[actor] = key;
      if (!_requiresRosterAck) entry.replicated.complete();
      final backupLink = _links.values
          .where((link) => link.admitted && link.actor == invite.backup!.actor)
          .firstOrNull;
      if (backupLink != null) _sendNextRosterEntry(backupLink);
    }
    // Once failover can be enabled, a new rider must not be admitted during
    // a partition unless the backup already holds their enrollment.
    try {
      await entry.replicated.future.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      if (_current(peer, link)) {
        await _wire(peer, {
          't': 'enrollmentWaiting',
          'p': _mac(link.key!, ['enrollment waiting', ...link.transcript!]),
        });
      }
      return false;
    }
    return _current(peer, link);
  }

  // Both phones work out the same secret key without ever sending it.
  // This is called a key exchange (X25519).
  Future<String> _traffic(
    alg.SimpleKeyPair local,
    String remote,
    List<Object?> transcript,
  ) async {
    final shared = await alg.X25519().sharedSecretKey(
      keyPair: local,
      remotePublicKey: alg.SimplePublicKey(
        base64Url.decode(remote),
        type: alg.KeyPairType.x25519,
      ),
    );
    if ((await shared.extractBytes()).every((b) => b == 0)) {
      throw const FormatException('Invalid exchange');
    }
    final key = await alg.Hkdf(hmac: alg.Hmac.sha256(), outputLength: 32)
        .deriveKey(
          secretKey: shared,
          nonce: base64Url.decode(invite.secret),
          info: utf8.encode(jsonEncode(transcript)),
        );
    return base64Url.encode(await key.extractBytes());
  }

  String _tag(_Link link, bool fromHost, int counter, String body) =>
      _mac(link.key!, ['message', fromHost, counter, body]);

  Future<void> _authenticate(String peer, _Link link, BleJson m) async {
    final me = connection.participantId;
    if (host && m['t'] == 'hello' && link.actor == null) {
      final actor = m['id'] as String;
      final pk = m['pk'] as String;
      final cx = m['x'] as String;
      final nonce = m['c'] as String;
      final pinned = _pins[actor];
      if (!validNearbyId(actor) ||
          actor == me ||
          (recoveryAdvertiser && actor != invite.backup?.actor) ||
          !validNearbyKey(pk) ||
          !validNearbyKey(cx) ||
          !validNearbyKey(nonce) ||
          (_links.values.any((l) => l.actor == actor)) ||
          (pinned != null && pinned != pk) ||
          (authorityEpoch > 1 && pinned == null)) {
        throw const FormatException('Unrecognized rider identity');
      }
      link.actor = actor;
      link.publicKey = pk;
      final ephemeral = await alg.X25519().newKeyPair();
      final hx = base64Url.encode((await ephemeral.extractPublicKey()).bytes);
      final t = _transcript(
        actor,
        pk,
        nonce,
        link.nonce,
        cx,
        hx,
        _predecessorSequence,
      );
      final sig = await _signature('host', t);
      final key = await _traffic(ephemeral, cx, t);
      if (!_current(peer, link)) return;
      link.transcript = t;
      link.key = key;
      await _wire(peer, {
        't': 'challenge',
        'h': link.nonce,
        'x': hx,
        'base': _predecessorSequence,
        'sig': sig,
      });
    } else if (!host &&
        m['t'] == 'challenge' &&
        link.actor == null &&
        link.ephemeral != null) {
      final base = m['base'] as int;
      final nonce = m['h'] as String;
      final hx = m['x'] as String;
      if (base < 0 ||
          (_handshakeEpoch == 1 && base != 0) ||
          !validNearbyKey(nonce) ||
          !validNearbyKey(hx)) {
        throw const FormatException('Invalid authority transcript');
      }
      final ephemeral = link.ephemeral!;
      final cx = base64Url.encode((await ephemeral.extractPublicKey()).bytes);
      final t = _transcript(me, _publicKey, link.nonce, nonce, cx, hx, base);
      await _verify('host', t, authority.publicKey, m['sig']);
      if (!_current(peer, link)) return;
      if (_handshakeEpoch > 1 &&
          (base < _predecessorSequence ||
              (authorityEpoch > 1 &&
                  signedBaseSequence != null &&
                  base != signedBaseSequence))) {
        if (_searchBoth) {
          // This pinned backup signed an obsolete predecessor. Never
          // downgrade a committed successor. Before commitment, keep trying
          // only the primary rather than repeatedly selecting the stale peer.
          _rejectedCandidate = true;
          _candidateEpoch = null;
        }
        onStatus(const NearbyStatus(NearbyState.staleSuccessor));
        _drop(peer, close: true);
        return;
      }
      final key = await _traffic(ephemeral, hx, t);
      final sig = await _signature('rider', t);
      final enrollment = _recordsEnrollment(me)
          ? await _signature('enrollment', _enrollmentProof(me, _publicKey))
          : null;
      if (!_current(peer, link)) return;
      _signedBaseSequence = base;
      link.actor = authority.actor;
      link.key = key;
      link.transcript = t;
      link.ephemeral = null;
      await _wire(peer, {
        't': 'proof',
        'sig': sig,
        'enrollment': ?enrollment,
        'p': _mac(key, ['rider finish', ...t]),
      });
    } else if (host &&
        m['t'] == 'proof' &&
        link.transcript != null &&
        !link.admitted) {
      final t = link.transcript!;
      if (!_equal(_mac(link.key!, ['rider finish', ...t]), m['p'])) {
        throw const FormatException('Invalid key confirmation');
      }
      await _verify('rider', t, link.publicKey!, m['sig']);
      if (!_current(peer, link) || !await _registerRider(peer, link, m)) return;
      if (!_current(peer, link)) return;
      final replicatesRoster =
          authorityEpoch == 1 && link.actor == invite.backup?.actor;
      _pins[link.actor!] = link.publicKey!;
      await _wire(peer, {
        't': 'welcome',
        'p': _mac(link.key!, ['host finish', ...t]),
      });
      if (!_current(peer, link)) return;
      link.admitted = true;
      onStatus(NearbyStatus(NearbyState.peerConnected, link.actor));
      if (replicatesRoster && !recoveryAdvertiser) _sendNextRosterEntry(link);
    } else if (!host &&
        m['t'] == 'welcome' &&
        link.transcript != null &&
        !link.admitted &&
        _equal(_mac(link.key!, ['host finish', ...link.transcript!]), m['p'])) {
      link.admitted = true;
      onStatus(NearbyStatus(NearbyState.peerConnected, link.actor));
    } else if (!host &&
        m['t'] == 'enrollmentWaiting' &&
        link.transcript != null &&
        !link.admitted &&
        _equal(
          _mac(link.key!, ['enrollment waiting', ...link.transcript!]),
          m['p'],
        )) {
      onStatus(const NearbyStatus(NearbyState.enrollmentWaitingForBackup));
      _drop(peer, close: true);
    } else {
      throw const FormatException('Unexpected handshake');
    }
  }
}
