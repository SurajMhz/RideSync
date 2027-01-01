// Who is who in a Bluetooth ride, and the private invite in the ride QR code.
// Used by native_ble_bridge.dart, offline_ble_transport.dart and ride_invite.dart.
//
// There is no server that knows the riders, so each phone has a key pair. The
// private key stays on the phone and signs messages. The public key is shared,
// and anyone can use it to check that a signature is real.

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' show Ed25519, SimpleKeyPair;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/ride_snapshot.dart';
import 'ride_transport.dart';

bool validNearbyId(Object? value) =>
    value is String && value.isNotEmpty && utf8.encode(value).length <= 128;

// A new random secret of 32 bytes, written as text.
String nearbyNonce() {
  final random = Random.secure();
  return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
}

// This rejects obvious degenerate encodings. It cannot establish entropy.
bool validNearbyKey(Object? value) {
  if (value is! String || !RegExp(r'^[A-Za-z0-9_-]{43}=$').hasMatch(value)) {
    return false;
  }
  final bytes = base64Url.decode(value);
  if (base64Url.encode(bytes) != value || bytes.toSet().length < 8) {
    return false;
  }
  for (var period = 1; period <= 16; period++) {
    if (Iterable<int>.generate(32 - period)
        .every((i) => bytes[i] == bytes[i + period])) {
      return false;
    }
  }
  final delta = (bytes[1] - bytes[0]) & 255;
  return !Iterable<int>.generate(31)
      .every((i) => ((bytes[i + 1] - bytes[i]) & 255) == delta);
}

/// Share the backup phone's public descriptor with the host while parked.
/// The public key is copied into the immutable ride invitation before joining.
final class NearbyIdentity {
  NearbyIdentity(this.sessionId, this.actor, this.publicKey) {
    if (!validNearbyId(sessionId) ||
        !validNearbyId(actor) ||
        !validNearbyKey(publicKey)) {
      throw const FormatException('Invalid nearby identity');
    }
  }
  final String sessionId, actor, publicKey;
  List<String> get _fields => [actor, publicKey];

  bool matches(NearbyIdentity other) =>
      sessionId == other.sessionId &&
      actor == other.actor &&
      publicKey == other.publicKey;

  static Future<NearbyIdentity> forDevice(
    String sessionId,
    String actor,
  ) async {
    final pair = await nearbySigningKey(sessionId, actor);
    return NearbyIdentity(
      sessionId,
      actor,
      base64Url.encode((await pair.extractPublicKey()).bytes),
    );
  }

  String get payload =>
      jsonEncode(['RideSync backup v1', sessionId, ..._fields]);
  factory NearbyIdentity.parse(String payload) {
    final fields = jsonDecode(payload);
    if (fields is! List ||
        fields.length != 4 ||
        fields.first != 'RideSync backup v1') {
      throw const FormatException('Invalid backup descriptor');
    }
    return NearbyIdentity(
      fields[1] as String,
      fields[2] as String,
      fields[3] as String,
    );
  }
}

const _storage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
Future<String>? _loadingSeed;
Future<String> _readSeed() async {
  const name = 'ridesync.nearby.device.v1';
  final existing = await _storage.read(key: name);
  if (existing != null) {
    if (!validNearbyKey(existing)) {
      throw StateError('Invalid nearby identity seed');
    }
    return existing;
  }
  final seed = nearbyNonce();
  await _storage.write(key: name, value: seed);
  return seed;
}

// Makes the key pair for one ride from the phone's saved secret. The same ride
// always gives the same keys, and no two rides share them.
Future<SimpleKeyPair> nearbySigningKey(String sessionId, String actor) async {
  if (!validNearbyId(sessionId) || !validNearbyId(actor)) {
    throw ArgumentError('Invalid ride identity');
  }
  final loading = _loadingSeed ??= _readSeed();
  late final String seed;
  try {
    seed = await loading;
  } catch (_) {
    if (identical(loading, _loadingSeed)) _loadingSeed = null;
    rethrow;
  }
  final bytes = Hmac(sha256, base64Url.decode(seed))
      .convert(
        utf8.encode(
          jsonEncode(['RideSync Ed25519 identity v1', sessionId, actor]),
        ),
      )
      .bytes;
  return Ed25519().newKeyPairFromSeed(bytes);
}

// Holds the host's public key (and the backup's, if there is one) and a secret.
// Whoever has the invite can try to join, so it must stay inside the group.
final class NearbyInvite {
  NearbyInvite._(this.primary, this.backup, this.secret, this.generatedHere) {
    if (!validNearbyKey(secret) ||
        (backup != null &&
            (backup!.sessionId != primary.sessionId ||
                backup!.actor == primary.actor ||
                backup!.publicKey == primary.publicKey))) {
      throw const FormatException('Invalid nearby invitation');
    }
  }
  final NearbyIdentity primary;
  final NearbyIdentity? backup;
  final String secret;
  final bool generatedHere;
  String get sessionId => primary.sessionId;

  static Future<NearbyInvite> create(
    String sessionId,
    String hostId, {
    NearbyIdentity? backup,
  }) async => NearbyInvite._(
    await NearbyIdentity.forDevice(sessionId, hostId),
    backup,
    nearbyNonce(),
    true,
  );

  String get payload => Uri(
    scheme: 'ridesync',
    host: 'nearby',
    path: '/v2',
    fragment: base64Url.encode(
      utf8.encode(
        jsonEncode([sessionId, primary._fields, backup?._fields, secret]),
      ),
    ),
  ).toString();

  factory NearbyInvite.parse(String payload) {
    if (payload.length > 4096) {
      throw const FormatException('Invalid nearby invitation');
    }
    final uri = Uri.parse(payload);
    if (uri.scheme != 'ridesync' ||
        uri.authority != 'nearby' ||
        uri.path != '/v2' ||
        uri.hasQuery) {
      throw const FormatException('Scan or paste the complete nearby invite');
    }
    final fields = jsonDecode(utf8.decode(base64Url.decode(uri.fragment)));
    if (fields is! List ||
        fields.length != 4 ||
        fields[0] is! String ||
        fields[3] is! String) {
      throw const FormatException('Invalid nearby invitation');
    }
    NearbyIdentity identity(Object? field) {
      if (field is! List ||
          field.length != 2 ||
          field[0] is! String ||
          field[1] is! String) {
        throw const FormatException('Invalid identity in invitation');
      }
      return NearbyIdentity(
        fields[0] as String,
        field[0] as String,
        field[1] as String,
      );
    }

    final result = NearbyInvite._(
      identity(fields[1]),
      fields[2] == null ? null : identity(fields[2]),
      fields[3] as String,
      false,
    );
    if (result.payload != payload) {
      throw const FormatException('Invalid invite encoding');
    }
    return result;
  }

  // The label can look up an already imported invite on this phone.
  String get shortCode => sha256
      .convert(utf8.encode(payload))
      .toString()
      .substring(0, 8)
      .toUpperCase();

  static NearbyInvite resolve(String code, Iterable<NearbyInvite> imported) =>
      imported.where((i) => i.shortCode == code.trim().toUpperCase()).single;

  NearbyRideConnection connectionFor(String actor) {
    if (!validNearbyId(actor)) throw ArgumentError('Invalid rider ID');
    return NearbyRideConnection._(this, actor);
  }
}

final class NearbyRideConnection extends RideConnection {
  NearbyRideConnection._(this.invite, String actor)
    : super(
        sessionId: invite.sessionId,
        participantId: actor,
        mode: RideMode.nearby,
        inviteSecret: invite.secret,
      );

  final NearbyInvite invite;
}
