// Reads and writes invites: a Bluetooth invite, a web link or a short code.
// Used by home_screen.dart, ride_lobby_screen.dart and scan_ride_screen.dart.

import 'dart:io';

import '../../core/ride/ride_server.dart';
import '../../core/transport/nearby_identity.dart';

/// Only the original invitation crosses devices. Recovery credentials and
/// backup claim tokens stay on the phone that owns them.
final class RideInvite {
  const RideInvite._(this.value, {this.nearby, this.server});

  final String value;
  final NearbyInvite? nearby;
  final Uri? server;

  // The server issues 16 random bytes encoded as unpadded base64url.
  static final _code = RegExp(r'^[A-Za-z0-9_-]{22}$');
  static final _webLink = RegExp(
    r'^https?://[^/?#\s\\]+/?#ride=([A-Za-z0-9_-]{22})$',
  );

  static bool _canLink(Uri uri) {
    final host = uri.host;
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host == '10.0.2.2' ||
        host == '10.0.3.2' ||
        host == '0.0.0.0' ||
        host == '::' ||
        InternetAddress.tryParse(host)?.isLoopback == true) {
      return false;
    }
    return uri.path.isEmpty || uri.path == '/';
  }

  static String onlinePayload(String code, Uri endpoint) {
    try {
      final server = RideServer.parse(endpoint.toString());
      if (_canLink(server)) {
        return server
            .replace(
              scheme: server.scheme == 'wss' ? 'https' : 'http',
              path: '/',
              fragment: 'ride=$code',
            )
            .toString();
      }
    } on FormatException {
      // A custom endpoint may support the app without serving a web player.
    }
    return code;
  }

  /// Parse without making a connection or changing the saved ride server.
  static RideInvite? tryParse(String text) {
    if (text.length > 4096) return null;
    final value = text.trim();
    try {
      if (value.startsWith('ridesync://nearby/')) {
        return RideInvite._(value, nearby: NearbyInvite.parse(value));
      }
      if (_code.hasMatch(value)) return RideInvite._(value);
      final match = _webLink.firstMatch(value);
      if (match == null) return null;
      final endpoint = RideServer.parse(value.split('#').first);
      if (!_canLink(endpoint)) return null;
      return RideInvite._(match.group(1)!, server: endpoint);
    } on FormatException {
      return null;
    }
  }
}
