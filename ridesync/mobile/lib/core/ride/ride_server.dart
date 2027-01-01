// The address of the ride server: checks what the rider typed and remembers it.
// Used by ride_controller.dart, home_screen.dart, ride_invite.dart and
// app_installer.dart.

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Only a user-selected address is stored here. The online transport keeps
/// credentials in its own records scoped to the full endpoint and rider.
abstract final class RideServer {
  static const _key = 'ridesync.online.server.v1';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _timeout = Duration(seconds: 2);
  static const launcherPort = 38147;

  static Uri parse(String value) {
    final input = value.trim();
    const invalid = FormatException('Enter a local IP or a valid server URL.');
    if (input.isEmpty || RegExp(r'[\s\\]').hasMatch(input)) throw invalid;
    final bare = !input.contains('://');
    final address = bare ? 'ws://$input' : input;
    final uri = Uri.tryParse(address);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) throw invalid;
    final authority = address
        .substring(address.indexOf('://') + 3)
        .split('/')
        .first;
    if (authority.contains('@') ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException(
        'Remove credentials, query parameters and fragments.',
      );
    }
    if (authority.contains('%') ||
        RegExp(r':0*$').hasMatch(authority) ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw invalid;
    }
    final scheme = switch (uri.scheme) {
      'http' || 'ws' => 'ws',
      'https' || 'wss' => 'wss',
      _ => throw invalid,
    };
    if (scheme == 'ws' && !_localHost(uri.host)) {
      throw const FormatException(
        'Use HTTPS or WSS outside a private network.',
      );
    }
    return uri.replace(
      scheme: scheme,
      port: bare && !uri.hasPort ? launcherPort : null,
      path: uri.path == '/' ? '' : uri.path,
    );
  }

  // True for addresses inside a home network: 10.x, 172.16 to 172.31 and 192.168.x.
  // Only those may be used without encryption (ws:// instead of wss://).
  static bool _localHost(String host) {
    if (host == 'localhost') return true;
    final ip = InternetAddress.tryParse(host);
    if (ip == null) return false;
    if (ip.type == InternetAddressType.IPv6) return ip.isLoopback;
    if (ip.address != host) return false;
    final bytes = ip.rawAddress;
    return ip.isLoopback ||
        bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }

  static Future<Uri?> load() async {
    try {
      final saved = await _storage.read(key: _key).timeout(_timeout);
      return saved == null ? null : parse(saved);
    } on Object {
      return null;
    }
  }

  static Future<bool> save(Uri? endpoint) async {
    try {
      if (endpoint == null) {
        await _storage.delete(key: _key).timeout(_timeout);
      } else {
        await _storage
            .write(key: _key, value: endpoint.toString())
            .timeout(_timeout);
      }
      return true;
    } on Object {
      return false;
    }
  }
}
