// The part of the "Share app" screen that shares the web player.

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../sharing/shareable_qr.dart';
import 'app_installer.dart';

/// A link to the standalone web player also works for friends on iPhone.
/// Sharing a player address never switches this phone's ride server.
class PlayerShare extends StatefulWidget {
  const PlayerShare({super.key, required this.rideServer});
  final Uri rideServer;

  @override
  State<PlayerShare> createState() => _PlayerShareState();
}

class _PlayerShareState extends State<PlayerShare> {
  late final _input = TextEditingController(
    text: playerLink(widget.rideServer.toString())?.toString() ?? '',
  );
  Uri? _qr;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Uri? _validate() {
    final url = playerLink(_input.text.trim());
    setState(
      () => _error = url == null
          ? 'Enter the shared Wi-Fi IP or an HTTPS player address.'
          : null,
    );
    return url;
  }

  Future<void> _sendLink() async {
    final url = _validate();
    if (url == null) return;
    final box = context.findRenderObject() as RenderBox;
    try {
      await SharePlus.instance.share(
        ShareParams(
          uri: url,
          title: 'RideSync web player',
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } on Object {
      if (mounted) {
        setState(() => _error = 'Could not share this link. Try Show QR.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qr = _qr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        const Text(
          'Use the address from RideSync Wi-Fi.cmd on your PC, or your hosted web player. Friends can open it in a browser without installing the app.',
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _input,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Web player address',
            hintText: 'Wi-Fi address or HTTPS link',
            errorText: _error,
            errorMaxLines: 3,
          ),
          onChanged: (_) => setState(() {
            _qr = null;
            _error = null;
          }),
        ),
        const SizedBox(height: 12),
        if (qr == null)
          FilledButton.icon(
            icon: const Icon(Icons.qr_code),
            label: const Text('Show QR'),
            onPressed: () {
              final url = _validate();
              if (url != null) {
                FocusScope.of(context).unfocus();
                setState(() => _qr = url);
              }
            },
          )
        else ...[
          ShareableQr(
            payload: qr.toString(),
            label: 'RideSync web player',
            hint: 'Scan with a phone camera. For a local address, stay on the same Wi-Fi and keep the PC running.',
          ),
          CopyShareLink(url: qr),
        ],
        const SizedBox(height: 10),
        OutlinedButton.icon(
          icon: const Icon(Icons.share_outlined),
          onPressed: _sendLink,
          label: const Text('Share link'),
        ),
      ],
    );
  }
}
