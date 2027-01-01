// The "Share app" screen: send the app to a friend by QR code or as a file.
// Opened from the home screen and the lobby. app_installer.dart finds the app file,
// apk_server.dart lets a friend download it and player_share.dart offers the web
// player.

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../sharing/shareable_qr.dart';
import 'apk_server.dart';
import 'app_installer.dart';
import 'player_share.dart';

class ShareAppScreen extends StatefulWidget {
  const ShareAppScreen({super.key, required this.rideServer});
  final Uri rideServer;

  static Future<void> open(BuildContext context, Uri rideServer) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ShareAppScreen(rideServer: rideServer),
        ),
      );

  @override
  State<ShareAppScreen> createState() => _ShareAppScreenState();
}

class _ShareAppScreenState extends State<ShareAppScreen> {
  AppInstaller? _installer;
  ApkServer? _sharing;
  List<WifiAddress> _choices = [];
  WifiAddress? _selected;
  bool _loading = true;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    unawaited(_sharing?.close());
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final installer = await AppInstaller.installed();
      if (!mounted) return;
      _installer = installer;
      if (installer != null) await _refreshWifi();
    } on Object {
      _message = 'Could not read this installation. You can share the web player below.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshWifi() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final choices = await wifiAddresses();
      if (!mounted) return;
      _choices = choices;
      _selected = choices.firstOrNull;
    } on Object {
      _choices = [];
      _selected = null;
      _message = 'Could not check Wi-Fi. You can still send the APK directly.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send(AppInstaller installer) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await installer.send();
    } on Object {
      _message = 'Android sharing is unavailable. Try the Wi-Fi QR instead.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showQr(AppInstaller installer, WifiAddress network) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final session = await ApkServer.start(
        address: network.ip,
        apk: installer.apk,
        version: installer.version,
        onExpired: () {
          if (!mounted) return;
          setState(() {
            _sharing = null;
            _message = 'Sharing ended. Show a new QR to share again.';
          });
        },
      );
      if (!mounted) {
        await session.close();
        return;
      }
      _sharing = session;
    } on Object {
      _message = 'Could not start sharing. Check the hotspot or Wi-Fi connection and refresh.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _stop() {
    unawaited(_sharing?.close());
    setState(() {
      _sharing = null;
      _message = 'Sharing stopped. The old QR has expired.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final installer = _installer;
    final session = _sharing;
    final selected = _selected;
    final theme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Share app')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                children: [
                  if (session != null) ...[
                    Text('Scan to get RideSync', style: theme.headlineSmall),
                    const SizedBox(height: 8),
                    const Text(
                      'Use the receiving phone’s camera on the same Wi-Fi or hotspot. Tap Download APK to save the installer.',
                    ),
                    const SizedBox(height: 18),
                    ShareableQr(
                      payload: session.url.toString(),
                      label: 'RideSync Android installer',
                      hint:
                          'Keep this screen open until the download finishes. Sharing ends at ${TimeOfDay.fromDateTime(session.expiresAt).format(context)}.',
                    ),
                    const SizedBox(height: 8),
                    CopyShareLink(url: session.url),
                    OutlinedButton.icon(
                      onPressed: _stop,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Stop sharing'),
                    ),
                  ] else ...[
                    if (_message != null) ...[
                      Semantics(liveRegion: true, child: Text(_message!)),
                      const SizedBox(height: 16),
                    ],
                    if (installer != null) ...[
                      Text('RideSync for Android', style: theme.headlineSmall),
                      const SizedBox(height: 6),
                      Text(
                        'Version ${installer.version} · ${(installer.size / 1000000).toStringAsFixed(1)} MB',
                      ),
                      const SizedBox(height: 22),
                      Text('Share by QR', style: theme.titleMedium),
                      const SizedBox(height: 8),
                      const Text(
                        'Connect both phones to the same trusted Wi-Fi or hotspot. Anyone on that network with this QR can download the app for 10 minutes. Your rides and music library stay private.',
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: _choices.length > 1
                                ? DropdownButton<WifiAddress>(
                                    isExpanded: true,
                                    value: selected,
                                    items: [
                                      for (final option in _choices)
                                        DropdownMenuItem(
                                          value: option,
                                          child: Text(
                                            '${option.device} · ${option.ip.address}',
                                          ),
                                        ),
                                    ],
                                    onChanged: _busy
                                        ? null
                                        : (item) =>
                                              setState(() => _selected = item),
                                  )
                                : Text(
                                    selected == null
                                        ? 'No Wi-Fi connection found. Connect and tap refresh.'
                                        : '${selected.device} · ${selected.ip.address}',
                                  ),
                          ),
                          IconButton(
                            tooltip: 'Refresh Wi-Fi',
                            onPressed: _busy ? null : _refreshWifi,
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: _busy || selected == null
                            ? null
                            : () => _showQr(installer, selected),
                        icon: const Icon(Icons.qr_code),
                        label: const Text('Show QR'),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _send(installer),
                        icon: const Icon(Icons.share_outlined),
                        label: const Text('Send APK'),
                      ),
                      const SizedBox(height: 20),
                      ExpansionTile(
                        title: const Text('Share the web player'),
                        tilePadding: EdgeInsets.zero,
                        children: [PlayerShare(rideServer: widget.rideServer)],
                      ),
                    ] else ...[
                      Text('Share the web player', style: theme.headlineSmall),
                      const SizedBox(height: 10),
                      if (Platform.isAndroid && _message == null)
                        const Text(
                          'This installation has no standalone APK. Share the player link instead.',
                        ),
                      PlayerShare(rideServer: widget.rideServer),
                    ],
                  ],
                ],
              ),
      ),
    );
  }
}
