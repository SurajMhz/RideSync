// Finds this app's own install file, the phone's Wi-Fi addresses and the web
// player link. Used by share_app_screen.dart and player_share.dart. The Android
// half is in MainActivity.kt and InstallerProvider.kt.

import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/ride/ride_server.dart';

/// Only a complete, single-file installation can be sent to another device.
/// On iOS or a split Android installation we offer the web player instead.
final class AppInstaller {
  const AppInstaller._(this.apk, this.version, this.size);
  static const _bridge = MethodChannel('ridesync/app_share');

  final File apk;
  final String version;
  final int size;

  static Future<AppInstaller?> installed() async {
    if (!Platform.isAndroid) return null;
    final info = await _bridge.invokeMapMethod<String, String>('installer');
    if (info == null) return null;
    final file = File(info['path']!);
    return AppInstaller._(file, info['version']!, await file.length());
  }

  Future<void> send() => _bridge.invokeMethod<void>('shareInstaller');
}

typedef WifiAddress = ({String device, InternetAddress ip});

/// Avoid cellular data, VPN and loopback adapters. Android names Wi-Fi and
/// tethering interfaces differently across manufacturers.
Future<List<WifiAddress>> wifiAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  final wifi = RegExp(
    r'^(?:wlan|swlan|wifi|ap|softap|sap|wl|bridge|br|hotspot|eth|en)[\d_.-]*$',
    caseSensitive: false,
  );
  final choices = <WifiAddress>[];
  for (final network in interfaces) {
    if (!wifi.hasMatch(network.name)) continue;
    for (final ip in network.addresses) {
      final b = ip.rawAddress;
      if (b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168)) {
        choices.add((device: network.name, ip: ip));
      }
    }
  }
  return choices;
}

/// Share only the player origin, never the current room or any credentials.
Uri? playerLink(String address) {
  if (address.length > 512) return null;
  try {
    final server = RideServer.parse(address);
    final host = server.host;
    final ip = InternetAddress.tryParse(host);
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        ip?.isLoopback == true ||
        const {'0.0.0.0', '::', '10.0.2.2', '10.0.3.2'}.contains(host) ||
        (server.path.isNotEmpty && server.path != '/')) {
      return null;
    }
    return server.replace(
      scheme: server.scheme == 'ws' ? 'http' : 'https',
      path: '/',
    );
  } on FormatException {
    return null;
  }
}
