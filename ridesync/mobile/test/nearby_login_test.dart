// Checks who may enter a Nearby ride. A real host (NativeBleBridge) runs with
// its Bluetooth plugin replaced by a fake channel. The rider's side of the
// login is written out here, so a change to the host's checks cannot also
// change what these tests expect.
import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ridesync/core/transport/native_ble_bridge.dart';
import 'package:ridesync/core/transport/nearby_identity.dart';

typedef Json = Map<String, Object?>;

const _ble = MethodChannel('com.ridesync/ble');
const _bleEvents = EventChannel('com.ridesync/ble/events');

String _mac(List<int> key, List<Object?> parts) => base64Url.encode(
  hash.Hmac(hash.sha256, key).convert(utf8.encode(jsonEncode(parts))).bytes,
);

class _Host {
  late NearbyInvite invite;
  late NativeBleBridge bridge;
  late MockStreamHandlerEventSink radio;
  late String run;
  final sent = <String, List<Json>>{};
  final closed = <String>{};
  final received = <Json>[];

  Future<void> start() async {
    FlutterSecureStorage.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      _bleEvents,
      MockStreamHandler.inline(onListen: (_, sink) => radio = sink),
    );
    messenger.setMockMethodCallHandler(_ble, (call) async {
      if (call.method == 'startHost') run = (call.arguments as Map)['run'];
      if (call.method == 'sendMessage') {
        final frame =
            jsonDecode((call.arguments as Map)['json'] as String) as Json;
        final peer = frame['peerId']! as String;
        if (frame['close'] == true) {
          closed.add(peer);
        } else {
          sent
              .putIfAbsent(peer, () => [])
              .add(jsonDecode(frame['data']! as String) as Json);
        }
      }
      return null;
    });
    invite = await NearbyInvite.create('ride', 'host');
    bridge = NativeBleBridge(invite.connectionFor('host'), host: true)
      ..onStatus = ((_) {})
      ..onMessage = ((_, message) => received.add(message));
    await bridge.start();
  }

  void emit(Json event) => radio.success({...event, 'run': run});

  void deliver(String peer, Json message) => emit({
    'type': 'messageReceived',
    'peerId': peer,
    'json': jsonEncode(message),
  });

  /// Wait for the host to answer this phone or to drop it.
  Future<Json?> reply(String peer) async {
    for (var i = 0; i < 300; i++) {
      final replies = sent[peer];
      if (replies != null && replies.isNotEmpty) return replies.removeAt(0);
      if (closed.contains(peer)) return null;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('The host neither answered nor dropped $peer.');
  }
}

class _Rider {
  _Rider(this.host, this.peer, this.actor);
  final _Host host;
  final String peer, actor;
  late SimpleKeyPair signing;
  late List<int> key;

  /// Returns whether the host let this phone in.
  Future<bool> login({
    SimpleKeyPair? identity,
    SimpleKeyPair? signWith,
    String? secret,
  }) async {
    signing = identity ?? await Ed25519().newKeyPair();
    final exchange = await X25519().newKeyPair();
    Future<String> public(SimpleKeyPair pair) async =>
        base64Url.encode((await pair.extractPublicKey()).bytes);
    final pk = await public(signing), x = await public(exchange);
    final nonce = nearbyNonce();
    host
      ..emit({'type': 'peerConnected', 'peerId': peer})
      ..deliver(peer, {
        't': 'hello',
        'id': actor,
        'c': nonce,
        'x': x,
        'pk': pk,
      });
    final challenge = await host.reply(peer);
    if (challenge == null) return false;

    final primary = host.invite.primary;
    final transcript = [
      'RideSync signed key exchange v2',
      'ride',
      'host',
      0,
      0,
      'host',
      primary.publicKey,
      1,
      actor,
      pk,
      nonce,
      challenge['h'],
      x,
      challenge['x'],
    ];
    final shared = await X25519().sharedSecretKey(
      keyPair: exchange,
      remotePublicKey: SimplePublicKey(
        base64Url.decode(challenge['x']! as String),
        type: KeyPairType.x25519,
      ),
    );
    final traffic = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: shared,
      nonce: base64Url.decode(secret ?? host.invite.secret),
      info: utf8.encode(jsonEncode(transcript)),
    );
    key = await traffic.extractBytes();
    final signature = await Ed25519().sign(
      utf8.encode(jsonEncode(['rider', ...transcript])),
      keyPair: signWith ?? signing,
    );
    host.deliver(peer, {
      't': 'proof',
      'sig': base64Url.encode(signature.bytes),
      'p': _mac(key, ['rider finish', ...transcript]),
    });
    final welcome = await host.reply(peer);
    return welcome?['t'] == 'welcome' && host.bridge.actors.contains(actor);
  }

  void send(int counter, Json message, {List<int>? proofKey}) {
    final body = jsonEncode(message);
    host.deliver(peer, {
      't': 'data',
      'n': counter,
      'body': body,
      'p': _mac(proofKey ?? key, ['message', false, counter, body]),
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Host host;
  setUp(() async {
    host = _Host();
    await host.start();
  });
  tearDown(() => host.bridge.stop());

  test('a rider with the invite gets in', () async {
    expect(await _Rider(host, 'phone', 'maya').login(), isTrue);
  });

  test('a phone with the wrong invite secret is dropped', () async {
    final rider = _Rider(host, 'phone', 'maya');
    expect(await rider.login(secret: nearbyNonce()), isFalse);
    expect(host.closed, contains('phone'));
    expect(host.bridge.actors, isEmpty);
  });

  test('a phone that cannot sign with its own key is dropped', () async {
    final rider = _Rider(host, 'phone', 'maya');
    final other = await Ed25519().newKeyPair();
    expect(await rider.login(signWith: other), isFalse);
    expect(host.closed, contains('phone'));
  });

  test('nobody can pose as the host', () async {
    expect(await _Rider(host, 'phone', 'host').login(), isFalse);
  });

  test('only the same phone can return under a rider name', () async {
    final maya = _Rider(host, 'phone', 'maya');
    expect(await maya.login(), isTrue);
    host.emit({'type': 'peerDisconnected', 'peerId': 'phone'});

    expect(await _Rider(host, 'stranger', 'maya').login(), isFalse);
    expect(
      await _Rider(host, 'phone2', 'maya').login(identity: maya.signing),
      isTrue,
    );
  });

  test('a repeated message is ignored and the link is dropped', () async {
    final rider = _Rider(host, 'phone', 'maya');
    expect(await rider.login(), isTrue);
    rider
      ..send(1, {'t': 'probe'})
      ..send(1, {'t': 'probe'});
    expect(await host.reply('phone'), isNull);
    expect(host.received, hasLength(1));
  });

  test('a message with a false proof never reaches the ride', () async {
    final rider = _Rider(host, 'phone', 'maya');
    expect(await rider.login(), isTrue);
    rider.send(1, {'t': 'probe'}, proofKey: List.filled(32, 7));
    expect(await host.reply('phone'), isNull);
    expect(host.received, isEmpty);
  });
}
