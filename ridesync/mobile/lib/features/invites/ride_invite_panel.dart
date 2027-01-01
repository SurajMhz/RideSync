// The "Show ride QR" and "Copy" buttons in the lobby (ride_lobby_screen.dart).

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../sharing/shareable_qr.dart';

/// Keep the QR in the lobby so it disappears when the host loses the ride.
class RideInvitePanel extends StatefulWidget {
  const RideInvitePanel({
    super.key,
    required this.payload,
    required this.connected,
    required this.nearby,
  });

  final String payload;
  final bool connected;
  final bool nearby;

  @override
  State<RideInvitePanel> createState() => _RideInvitePanelState();
}

class _RideInvitePanelState extends State<RideInvitePanel> {
  bool _visible = false;

  bool get _web => widget.payload.startsWith('http');
  String get _copyLabel => _web ? 'Copy link' : 'Copy invite';

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.payload));
      _message('Private invite copied. Share only with your group.');
    } on Object {
      _message('Could not copy the invite. Try the QR instead.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final show = _visible && widget.connected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: widget.connected
                  ? () => setState(() => _visible = !show)
                  : null,
              icon: const Icon(Icons.qr_code),
              label: Text(show ? 'Hide ride QR' : 'Show ride QR'),
            ),
            TextButton.icon(
              onPressed: widget.connected ? _copy : null,
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: Text(_copyLabel),
            ),
          ],
        ),
        if (show) ...[
          const SizedBox(height: 12),
          ShareableQr(
            payload: widget.payload,
            label: 'Private RideSync invite',
            hint: widget.nearby
                ? 'Ask nearby friends to tap Join ride in RideSync and scan this code.'
                : _web
                ? 'Tap Join ride in RideSync or scan with a phone camera to open the browser player. Both phones need access to this server.'
                : 'On the same ride server, tap Join ride in RideSync and scan this code.',
          ),
        ],
      ],
    );
  }
}
