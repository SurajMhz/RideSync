// The connection to our server (server/src/server.ts) for online rides.
// OnlineRideCoordinator uses it. The browser does the same job in room.js.
//
// Read it in this order:
// 1. _open connects, creates or joins the ride and starts the heartbeat
// 2. _listen handles every message that comes in
// 3. _request sends something and waits for the answer
// 4. _scheduleRetry connects again after the signal was lost
// The rest makes sure that leaving a ride really reaches the server, even if the
// app is closed halfway.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../features/ride_lobby/track_readiness.dart';
import '../models/playback_command.dart';
import '../models/ride_snapshot.dart';
import '../models/track_info.dart';
import 'ride_transport.dart';

// Phone clocks differ, so rides use the server's clock ("room time"). We ask for
// the time, measure the trip and guess that the server answered halfway. The
// fastest of the last 8 answers is the most exact one.
class ClockSync {
  final _samples = <({int delay, double offset})>[];
  double _offset = 0;

  void observe(
    int clientSentAtMs,
    int roomReceivedAtMs,
    int clientReceivedAtMs,
  ) {
    final delay = clientReceivedAtMs - clientSentAtMs;
    if (delay < 0) return;
    _samples.add((
      delay: delay,
      offset: roomReceivedAtMs - clientSentAtMs - delay / 2,
    ));
    if (_samples.length > 8) _samples.removeAt(0);
    _offset = _samples.reduce((a, b) => a.delay < b.delay ? a : b).offset;
  }

  int toRoomTime(int localMonotonicMs) => (localMonotonicMs + _offset).round();
}

class OnlineRoomException implements Exception {
  const OnlineRoomException(this.code);
  final String code;

  bool get _endsMembership =>
      const {'room_closed', 'invalid_resume', 'superseded'}.contains(code);

  @override
  String toString() => 'Online room: $code';
}

class OnlineRoomSession {
  const OnlineRoomSession({
    required this.snapshot,
    required this.effectiveAtRoomMs,
    this.inviteCode,
    this.backupClaimToken,
  });
  final RideSnapshot snapshot;
  final int effectiveAtRoomMs;
  final String? inviteCode;

  /// Share privately with the selected backup rider.
  final String? backupClaimToken;
}

typedef _Message = Map<String, Object?>;
typedef _EntryKey = ({Uri url, String participantId, String? inviteCode});
typedef _Rider = ({Uri url, String participantId});

// The secret proof that this phone belongs to a ride. It is kept in the phone's
// secure storage, so the app can still leave that ride after a restart.
class _Entry {
  _Entry(
    this.key, {
    String? token,
    String? clientId,
    this.leaving = false,
    this.backupClaimToken,
  }) : token = token ?? _secret(),
       clientId = clientId ?? _secret();
  final _EntryKey key;
  static final _random = math.Random.secure();
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static String _secret() => base64Url
      .encode(List.generate(32, (_) => _random.nextInt(256)))
      .replaceAll('=', '');
  final String token;
  final String clientId;
  String? backupClaimToken;
  bool leaving;
  _Message get proof => {'resumeToken': token, 'clientId': clientId};

  static String storageKey(Uri url, String participantId) =>
      'ridesync.room.${sha256.convert(utf8.encode(jsonEncode([url.toString(), participantId])))}';

  // The app has no persistent active ride. Register each proof before sending
  // its first request. A process death then leaves a release-only lookup even
  // if the departure marker or the entry reply was lost.
  static const _indexKey = 'ridesync.departures.v1';
  static Future<void> _indexWrites = Future.value();
  static Future<void> _editIndex(void Function(_Message index) edit) {
    final result = _indexWrites.then((_) async {
      final raw = await _storage.read(key: _indexKey);
      final index = raw == null
          ? <String, Object?>{}
          : jsonDecode(raw) as _Message;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final key in index.keys.toList()) {
        final row = index[key] as _Message;
        if (storageKey(Uri.parse(row['url'] as String), row['id'] as String) !=
            key) {
          throw const FormatException('Invalid departure record');
        }
        if ((row['expires'] as int) <= now &&
            !OnlineRideTransport._owners.containsKey(key)) {
          await _storage.delete(key: key);
          await _storage.delete(key: '$key.departure');
          _pendingLeaves.remove(key);
          index.remove(key);
        }
      }
      edit(index);
      if (index.isEmpty) {
        await _storage.delete(key: _indexKey);
      } else {
        await _storage.write(key: _indexKey, value: jsonEncode(index));
      }
    });
    _indexWrites = result.catchError((Object _) {});
    return result;
  }

  static Future<List<_Rider>> abandoned(Uri url) async {
    final riders = <_Rider>[];
    await _editIndex((index) {
      for (final row in index.values.cast<_Message>()) {
        if (row['url'] == url.toString()) {
          riders.add((url: url, participantId: row['id'] as String));
        }
      }
    });
    return riders;
  }

  // Intent is separate from the credential so requesting leave never needs
  // to overwrite, or first successfully decode, the existing proof.
  static final _pendingLeaves = <String>{};
  static Future<void> markLeave(String key) {
    _pendingLeaves.add(key);
    return _storage.write(key: '$key.departure', value: 'pending');
  }

  static Future<bool> leavePending(String key) async =>
      _pendingLeaves.contains(key) ||
      await _storage.read(key: '$key.departure') != null;

  static Future<void> finishLeave(String key) async {
    await _storage.delete(key: '$key.departure');
    _pendingLeaves.remove(key);
    await _editIndex((index) => index.remove(key));
  }

  static Future<_Entry?> read(Uri url, String participantId) async {
    final encoded = await _storage.read(key: storageKey(url, participantId));
    if (encoded == null) return null;
    final record = jsonDecode(encoded) as _Message;
    return _Entry(
      (
        url: url,
        participantId: participantId,
        inviteCode: record['inviteCode'] as String?,
      ),
      token: record['resumeToken'] as String,
      clientId: record['clientId'] as String,
      leaving: record['leaving'] as bool,
      backupClaimToken: record['backupClaimToken'] as String?,
    );
  }

  Future<void> save() async {
    final lookup = storageKey(key.url, key.participantId);
    await _editIndex((index) {
      if (!index.containsKey(lookup) && index.length >= 16) {
        throw const OnlineRoomException('departure_limit');
      }
      index[lookup] ??= {
        'url': key.url.toString(),
        'id': key.participantId,
        // Room lifetime is 12 hours. Allow extra time for the first request.
        'expires': DateTime.now()
            .add(const Duration(hours: 13))
            .millisecondsSinceEpoch,
      };
    });
    await _storage.write(
      key: lookup,
      value: jsonEncode({
        ...proof,
        'inviteCode': leaving ? null : key.inviteCode,
        'leaving': leaving,
        if (!leaving && backupClaimToken != null)
          'backupClaimToken': backupClaimToken,
      }),
    );
  }

  Future<void> forget() async {
    final stored = await read(key.url, key.participantId);
    if (stored?.token == token && stored?.clientId == clientId) {
      final lookup = storageKey(key.url, key.participantId);
      await _storage.delete(key: lookup);
      await finishLeave(lookup);
    }
  }
}

typedef _Resume = ({Uri url, String participantId, String sessionId});

class OnlineRideTransport implements RideTransport {
  OnlineRideTransport();

  OnlineRideTransport.forRider(Uri url, String participantId)
    : _lookupRider = (url: url, participantId: participantId);

  /// Startup recovery only releases old client bindings on the configured
  /// endpoint. No join, resume, invite or queue is sent during recovery.
  static Future<bool> releaseAbandoned(Uri url) async {
    var complete = true;
    try {
      for (final rider in await _Entry.abandoned(url)) {
        final key = _Entry.storageKey(url, rider.participantId);
        if (_owners.containsKey(key)) continue;
        final transport = OnlineRideTransport.forRider(
          url,
          rider.participantId,
        );
        try {
          await transport.disconnect();
        } on Object {
          complete = false; // Keep the secure record for a later startup.
        } finally {
          await transport.dispose();
        }
      }
    } on Object {
      return false;
    }
    return complete;
  }

  final _monotonic = Stopwatch()..start();
  ClockSync _clock = ClockSync();
  final _events = StreamController<RideEvent>.broadcast();
  final _availability = LocalTrackAvailability();
  final _requests = <String, ({String type, Completer<void> done})>{};
  WebSocket? _socket;
  HttpClient? _dialing;
  Timer? _heartbeat;
  Timer? _retry;
  _Resume? _resume;
  _Entry? _entry;
  _Rider? _rider;
  // An explicit disconnect can use this lookup. Disposal only leaves an owned rider.
  _Rider? _lookupRider;
  Future<OnlineRoomSession>? _entering;
  ({Future<void> done, bool onlyPending})? _departure;
  static final _owners = <String, OnlineRideTransport>{};
  String? _storageKey;
  bool _inUse = false;
  // Goes up when we leave or connect again. Old work compares its number and stops
  // when it is no longer the newest. Many files here use this trick.
  int _generation = 0;
  int _requestId = 0;
  int _retryCount = 0;
  int _epoch = 0;
  static const _timeout = Duration(seconds: 10);

  @override
  Stream<RideEvent> get events => _events.stream;

  @override
  LocalTrackAvailability get availability => _availability;

  int roomTimeMs() => _clock.toRoomTime(_monotonic.elapsedMilliseconds);

  Future<OnlineRoomSession> createRoom({
    required Uri serverUrl,
    required String participantId,
    required List<TrackInfo> queue,
    String? backupHostId,
  }) => _start(serverUrl, participantId, {
    'type': 'create_room',
    'mode': 'online',
    'queue': queue.map((track) => track.toJson()).toList(),
    'backupHostId': ?backupHostId,
  });

  Future<OnlineRoomSession> joinRoom({
    required Uri serverUrl,
    required String participantId,
    required String inviteCode,
    String? expectedSessionId,
    String? backupClaimToken,
  }) => _start(serverUrl, participantId, {
    'type': 'join_room',
    'inviteCode': inviteCode.trim(),
    'backupClaimToken': ?backupClaimToken,
    'expectedSessionId': ?expectedSessionId,
  }, expectedSessionId: expectedSessionId);

  @override
  Future<void> connect(RideConnection connection) async {
    final url = connection.serverUrl;
    if (connection.mode != RideMode.online || url == null) {
      throw ArgumentError('An online ride requires its WebSocket URL.');
    }
    final current = _resume;
    if (current != null &&
        current.sessionId == connection.sessionId &&
        current.participantId == connection.participantId &&
        current.url == url) {
      if (_socket?.readyState != WebSocket.open ||
          _heartbeat?.isActive != true) {
        throw const OnlineRoomException('disconnected');
      }
      return;
    }
    await joinRoom(
      serverUrl: url,
      participantId: connection.participantId,
      inviteCode: connection.inviteSecret,
      expectedSessionId: connection.sessionId,
    );
  }

  Future<OnlineRoomSession> _start(
    Uri url,
    String id,
    _Message message, {
    String? expectedSessionId,
  }) async {
    if (_events.isClosed ||
        _inUse ||
        _entering != null ||
        _departure != null ||
        _storageKey != null) {
      throw StateError('Transport already in use or disposed.');
    }
    if (!{'ws', 'wss'}.contains(url.scheme) || url.host.isEmpty) {
      throw ArgumentError.value(url, 'serverUrl');
    }
    final key = (
      url: url,
      participantId: id,
      inviteCode: message['inviteCode'] as String?,
    );
    final storageKey = _Entry.storageKey(url, id);
    if (_owners.containsKey(storageKey)) {
      throw StateError('This rider already has an active online transport.');
    }
    _inUse = true;
    _clock = ClockSync();
    final generation = ++_generation;
    _status(RideConnectionStatus.connecting);
    _owners[storageKey] = this;
    _storageKey = storageKey;
    _rider = (url: url, participantId: id);
    _lookupRider = null;
    _entry = null;
    final entering = _recoverAndEnter(
      key,
      message,
      generation,
      expectedSessionId,
    );
    _entering = entering;
    try {
      return await entering;
    } finally {
      _entering = null;
    }
  }

  Future<OnlineRoomSession> _recoverAndEnter(
    _EntryKey key,
    _Message message,
    int generation,
    String? expectedSessionId,
  ) async {
    try {
      var entry = _entry = await _Entry.read(key.url, key.participantId);
      if (_departure != null || generation != _generation) {
        throw const OnlineRoomException('cancelled');
      }
      final storageKey = _Entry.storageKey(key.url, key.participantId);
      final pendingLeave = await _Entry.leavePending(storageKey);
      if (_departure != null) throw const OnlineRoomException('cancelled');
      if (entry != null &&
          (pendingLeave || entry.leaving || entry.key != key)) {
        entry.leaving = true;
        await entry.save();
        await _release(entry);
        await entry.forget();
        entry = _entry = null;
      }
      if (pendingLeave) await _Entry.finishLeave(storageKey);
      if (_departure != null || generation != _generation) {
        throw const OnlineRoomException('cancelled');
      }
      entry ??= _Entry(key);
      entry.backupClaimToken =
          message['backupClaimToken'] as String? ?? entry.backupClaimToken;
      await entry.save();
      _entry = entry;
      if (_departure != null || generation != _generation) {
        throw const OnlineRoomException('cancelled');
      }
      return await _open(
        key.url,
        key.participantId,
        {
          ...message,
          ...entry.proof,
          'backupClaimToken': ?entry.backupClaimToken,
        },
        generation,
        expectedSessionId,
      );
    } catch (error) {
      if (generation == _generation) {
        try {
          final entry = _entry;
          // A rejected entry request can still refer to a live binding.
          if (entry != null &&
              error is OnlineRoomException &&
              error._endsMembership) {
            _entry = null;
            await entry.forget();
          }
        } finally {
          _inUse = false;
          if (_departure == null) _releaseOwner();
          _status(RideConnectionStatus.disconnected);
        }
      }
      rethrow;
    }
  }

  // Step 1: connect, send who we are, wait for "room_entered".
  Future<OnlineRoomSession> _open(
    Uri url,
    String id,
    _Message message,
    int generation,
    String? expected,
  ) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    _dialing = client;
    WebSocket? opened;
    StreamIterator<dynamic>? iterator;
    try {
      final socket = opened = await WebSocket.connect(
        url.toString(),
        customClient: client,
      ).timeout(_timeout);
      if (_departure != null ||
          generation != _generation ||
          _entry?.leaving == true) {
        throw const OnlineRoomException('cancelled');
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 5);
      final input = iterator = StreamIterator<dynamic>(socket);
      final sent = _monotonic.elapsedMilliseconds;
      socket.add(
        jsonEncode({...message, 'participantId': id, 'clientSentAtMs': sent}),
      );
      if (!await input.moveNext().timeout(_timeout)) {
        throw OnlineRoomException(
          socket.closeReason == 'superseded' ? 'superseded' : 'disconnected',
        );
      }
      final received = _monotonic.elapsedMilliseconds;
      final reply = _decode(input.current);
      if (reply['type'] == 'request_error') {
        throw OnlineRoomException(reply['code'] as String);
      }
      if (reply['type'] != 'room_entered' || reply['clientSentAtMs'] != sent) {
        throw const FormatException('Invalid room entry reply.');
      }
      final snapshot = RideSnapshot.fromJson(reply['snapshot'] as _Message);
      if (snapshot.mode != RideMode.online ||
          (expected != null && snapshot.sessionId != expected) ||
          !snapshot.participantIds.contains(id)) {
        throw const FormatException('Unexpected membership in entry reply.');
      }
      final invite = reply['inviteCode'] as String?;
      final backupClaimToken = reply['backupClaimToken'] as String?;
      // A phone's monotonic time may advance differently during a long sleep.
      _clock = ClockSync()
        ..observe(sent, reply['roomReceivedAtMs'] as int, received);
      final anchor = reply['snapshotAtRoomMs'] as int;
      if (_departure != null ||
          generation != _generation ||
          _entry?.leaving == true) {
        throw const OnlineRoomException('cancelled');
      }
      _resume = (url: url, participantId: id, sessionId: snapshot.sessionId);
      _epoch = snapshot.epoch;
      _retryCount = 0;
      _events.add(RideSnapshotEvent(snapshot, effectiveAtRoomMs: anchor));
      _observeAvailableTracks(snapshot, socket);
      _status(RideConnectionStatus.connected);
      _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) {
        if (socket.readyState != WebSocket.open) return;
        socket.add(jsonEncode({'type': 'heartbeat', 'participantId': id}));
        socket.add(
          jsonEncode({
            'type': 'clock_probe',
            'clientSentAtMs': _monotonic.elapsedMilliseconds,
          }),
        );
      });
      unawaited(_listen(input, socket, generation, client));
      return OnlineRoomSession(
        snapshot: snapshot,
        effectiveAtRoomMs: anchor,
        inviteCode: invite,
        backupClaimToken: backupClaimToken,
      );
    } catch (_) {
      if (identical(_socket, opened)) _socket = null;
      if (iterator != null) unawaited(iterator.cancel());
      if (opened != null) unawaited(opened.close());
      client.close(force: true);
      rethrow;
    } finally {
      if (identical(_dialing, client)) _dialing = null;
    }
  }

  // Step 2: runs until the connection closes, one message at a time.
  Future<void> _listen(
    StreamIterator<dynamic> input,
    WebSocket socket,
    int generation,
    HttpClient client,
  ) async {
    try {
      while (await input.moveNext()) {
        if (generation != _generation || !identical(_socket, socket)) break;
        final message = _decode(input.current);
        switch (message['type']) {
          case 'clock_reply':
            _clock.observe(
              message['clientSentAtMs'] as int,
              message['roomReceivedAtMs'] as int,
              _monotonic.elapsedMilliseconds,
            );
          case 'request_ok':
            _requests.remove(message['requestId'])?.done.complete();
          case 'request_error':
            final error = OnlineRoomException(message['code'] as String);
            final request = _requests.remove(message['requestId']);
            if (request != null) {
              request.done.completeError(error);
            } else {
              _events.addError(error);
            }
          case 'room_snapshot':
            final snapshot = RideSnapshot.fromJson(
              message['snapshot'] as _Message,
            );
            if (snapshot.sessionId != _resume?.sessionId ||
                snapshot.mode != RideMode.online ||
                snapshot.epoch < _epoch ||
                !snapshot.participantIds.contains(_resume?.participantId)) {
              continue;
            }
            _epoch = snapshot.epoch;
            _events.add(
              RideSnapshotEvent(
                snapshot,
                effectiveAtRoomMs: message['snapshotAtRoomMs'] as int,
              ),
            );
            _observeAvailableTracks(snapshot, socket);
          case 'room_closed':
            for (final request in _requests.values.where(
              (item) => item.type == 'end_room',
            )) {
              request.done.complete();
            }
            _status(RideConnectionStatus.roomClosed);
            await _clearSession();
            return;
          default:
            final event = RideEvent.fromJson(message);
            if (event is RideHostChangedEvent) _epoch = event.epoch;
            _events.add(event);
        }
      }
    } on FormatException catch (error, stack) {
      if (generation == _generation) _events.addError(error, stack);
    } on TypeError catch (error, stack) {
      if (generation == _generation) _events.addError(error, stack);
    } on IOException {
      // Socket loss leaves local audio running. Resume fetches current authority.
    } finally {
      if (generation == _generation && identical(_socket, socket)) {
        _socket = null;
        _availability.reset();
        _heartbeat?.cancel();
        _failRequests();
        if (socket.closeReason == 'superseded') {
          await _terminal('superseded');
        } else if (_resume != null && _entry?.leaving == false) {
          _status(RideConnectionStatus.disconnected);
          _scheduleRetry(generation);
        }
      }
      unawaited(socket.close());
      client.close(force: true);
      await input.cancel();
    }
  }

  void _observeAvailableTracks(RideSnapshot snapshot, WebSocket socket) {
    final participant = _resume?.participantId;
    if (participant == null ||
        !identical(_socket, socket) ||
        _departure != null) {
      return;
    }
    _availability.observe(snapshot, socket, participant, (hashes) async {
      if (!identical(_socket, socket) || _departure != null) {
        throw const OnlineRoomException('disconnected');
      }
      await _request('report_tracks', {'hashes': hashes.toList()});
    });
  }

  // Step 4: wait 1, 2, 4 and then 8 seconds between tries, so a server in trouble
  // is not flooded.
  void _scheduleRetry(int generation) {
    final resume = _resume;
    final entry = _entry;
    if (resume == null ||
        entry == null ||
        entry.leaving ||
        generation != _generation) {
      return;
    }
    final seconds = math.min(8, 1 << math.min(_retryCount++, 3));
    _retry = Timer(Duration(seconds: seconds), () async {
      if (generation != _generation || entry.leaving) return;
      _status(RideConnectionStatus.connecting);
      try {
        await _open(
          resume.url,
          resume.participantId,
          {
            'type': 'resume_room',
            'sessionId': resume.sessionId,
            ...entry.proof,
            'automatic': true,
          },
          generation,
          resume.sessionId,
        );
      } catch (error) {
        if (generation != _generation) return;
        if (error is OnlineRoomException && error._endsMembership) {
          await _terminal(error.code);
          return;
        }
        _status(RideConnectionStatus.disconnected);
        _scheduleRetry(generation);
      }
    });
  }

  Future<void> _terminal(String code) async {
    _retry?.cancel();
    _events.addError(OnlineRoomException(code));
    _status(
      code == 'superseded'
          ? RideConnectionStatus.disconnected
          : RideConnectionStatus.roomClosed,
    );
    await _clearSession();
  }

  Future<void> _clearSession() async {
    _availability.reset();
    final entry = _entry;
    _entry = null;
    if (_departure == null) _rider = null;
    _resume = null;
    _inUse = false;
    try {
      await entry?.forget();
    } catch (error, stack) {
      if (!_events.isClosed) _events.addError(error, stack);
    } finally {
      _releaseOwner();
    }
  }

  static _Message _decode(dynamic frame) {
    if (frame is! String) throw const FormatException('Expected JSON text.');
    return jsonDecode(frame) as _Message;
  }

  @override
  Future<void> send(PlaybackCommand command) =>
      _request('submit_command', {'command': command.toJson()});

  Future<void> removeQueueTrack(int epoch, int sequence, String trackId) =>
      _request('remove_queue_track', {
        'epoch': epoch,
        'sequence': sequence,
        'trackId': trackId,
      });

  Future<void> endRoom() => _request('end_room', {'epoch': _epoch});

  // Step 3: every request has a number and the server repeats it in its answer.
  // A Completer is a promise that _listen fulfils when that answer arrives.
  Future<void> _request(String type, _Message body) async {
    final socket = _socket;
    if (_resume == null ||
        (_entry?.leaving == true && type != 'leave_room') ||
        socket == null ||
        socket.readyState != WebSocket.open ||
        _heartbeat?.isActive != true) {
      throw const OnlineRoomException('not_connected');
    }
    final id = (++_requestId).toString();
    final done = Completer<void>();
    _requests[id] = (type: type, done: done);
    try {
      socket.add(jsonEncode({'type': type, 'requestId': id, ...body}));
      await done.future.timeout(_timeout);
    } finally {
      _requests.remove(id);
    }
  }

  void _status(RideConnectionStatus status) =>
      _events.add(RideConnectionEvent(status, sessionId: _resume?.sessionId));

  void _failRequests() {
    for (final request in _requests.values) {
      if (!request.done.isCompleted) {
        request.done.completeError(const OnlineRoomException('disconnected'));
      }
    }
    _requests.clear();
  }

  @override
  Future<void> disconnect() =>
      _leave(_rider ?? _lookupRider, onlyPending: false);

  Future<void> _leave(_Rider? rider, {required bool onlyPending}) async {
    if (rider == null) return;
    final key = _Entry.storageKey(rider.url, rider.participantId);
    final previous = _departure;
    if (previous != null &&
        _storageKey == key &&
        (onlyPending || !previous.onlyPending)) {
      return previous.done;
    }
    final owner = _owners[key];
    if ((previous != null && _storageKey != key) ||
        (_rider != null && _rider != rider) ||
        (owner != null && !identical(owner, this)) ||
        (_inUse && (onlyPending || rider != _rider))) {
      throw StateError('This rider has an active online transport.');
    }
    final detached = _storageKey == null || previous != null;
    _owners[key] = this;
    _storageKey = key;
    if (onlyPending) {
      _lookupRider = rider;
    } else {
      _rider = rider;
    }
    final departure = _disconnect(
      rider,
      key,
      onlyPending: onlyPending,
      detached: detached,
      pendingCheck: previous?.done,
    );
    _departure = (done: departure, onlyPending: onlyPending);
    try {
      await departure;
      if (identical(_departure?.done, departure)) {
        _rider = null;
        _lookupRider = null;
      }
    } finally {
      if (identical(_departure?.done, departure)) {
        _releaseOwner();
        _departure = null;
      }
    }
  }

  void _releaseOwner() {
    if (identical(_owners[_storageKey], this)) _owners.remove(_storageKey);
    _storageKey = null;
  }

  /// Finish a departure recorded before the app restarted, without rejoining.
  Future<void> retryPendingLeave(Uri url, String participantId) =>
      _leave((url: url, participantId: participantId), onlyPending: true);

  /// Confirm an uncertain leave separately, without bringing the rider back
  /// online. This works even when the original entry reply never arrived.
  static Future<void> _release(_Entry entry) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    WebSocket? opened;
    try {
      final socket = opened = await WebSocket.connect(
        entry.key.url.toString(),
        customClient: client,
      ).timeout(_timeout);
      socket.add(
        jsonEncode({
          'type': 'release_entry',
          'participantId': entry.key.participantId,
          ...entry.proof,
        }),
      );
      final reply = _decode(await socket.first.timeout(_timeout));
      if (reply['type'] != 'entry_released') {
        throw const OnlineRoomException('leave_pending');
      }
    } finally {
      if (opened != null) unawaited(opened.close());
      client.close(force: true);
    }
  }

  Future<void> _disconnect(
    _Rider rider,
    String key, {
    required bool onlyPending,
    required bool detached,
    required Future<void>? pendingCheck,
  }) async {
    if (pendingCheck != null) {
      try {
        await pendingCheck;
        return; // The check already confirmed release or absence.
      } catch (_) {
        // The explicit caller still needs a release. Keep the same rider lock.
      }
    }
    // Let entry recovery identify the durable proof and settle any request
    // already on the wire before issuing its authenticated release.
    final entering = _entering;
    if (entering != null) {
      try {
        await entering;
      } catch (_) {
        // A failed entry read does not establish absence. Read again below.
      }
    }
    var entry = _entry;
    _retry?.cancel();
    var released = false;
    try {
      final markBeforeRead = !onlyPending && (entry == null || !detached);
      if (markBeforeRead) await _Entry.markLeave(key);
      if (entry == null || detached) {
        final stored = await _Entry.read(rider.url, rider.participantId);
        if (entry != null &&
            stored != null &&
            (stored.token != entry.token ||
                stored.clientId != entry.clientId)) {
          throw const OnlineRoomException('superseded');
        }
        entry = stored ?? entry;
      }
      if (!onlyPending && !markBeforeRead) await _Entry.markLeave(key);
      if (entry != null) {
        if (onlyPending && !entry.leaving && !await _Entry.leavePending(key)) {
          throw const OnlineRoomException('no_pending_leave');
        }
        _rider = rider;
        _entry = entry;
        entry.leaving = true;
        await entry.save();
        if (_socket?.readyState == WebSocket.open &&
            _heartbeat?.isActive == true) {
          try {
            await _request('leave_room', {});
            released = true;
          } catch (_) {
            // The response can be lost after the server already released the ID.
          }
        }
      }
    } finally {
      ++_generation;
      _heartbeat?.cancel();
      _dialing?.close(force: true);
      _failRequests();
      final socket = _socket;
      _socket = null;
      _availability.reset();
      if (_inUse) _status(RideConnectionStatus.disconnected);
      _resume = null;
      _inUse = false;
      if (socket != null) {
        await socket.close().timeout(_timeout, onTimeout: () {});
      }
    }
    if (entry != null && !released) {
      try {
        await _release(entry);
      } catch (_) {
        throw const OnlineRoomException('leave_pending');
      }
    }
    await entry?.forget();
    if (entry == null) await _Entry.finishLeave(key);
    if (identical(_entry, entry)) _entry = null;
  }

  Future<void> dispose() async {
    try {
      final departure = _departure;
      if (departure != null && departure.onlyPending) {
        try {
          await departure.done;
        } catch (_) {
          // The probe reports its own result. Disposing does not request leave.
        }
        // An explicit departure may have queued behind that probe.
        await _departure?.done;
      } else if (_inUse || _entering != null || departure != null) {
        await _leave(_rider, onlyPending: false);
      }
    } finally {
      _retry?.cancel();
      _heartbeat?.cancel();
      _dialing?.close(force: true);
      _releaseOwner();
      _lookupRider = null;
      await _events.close();
    }
  }
}
