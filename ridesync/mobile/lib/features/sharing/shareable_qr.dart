// A QR code with a "Share QR" button, and a "Copy link" button.
// Used for ride invites and for sharing the app.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

/// Use the same high-contrast symbol on screen and in the shared PNG.
class ShareableQr extends StatefulWidget {
  const ShareableQr({
    super.key,
    required this.payload,
    required this.label,
    required this.hint,
  });

  final String payload;
  final String label;
  final String hint;

  @override
  State<ShareableQr> createState() => _ShareableQrState();
}

class _ShareableQrState extends State<ShareableQr> {
  bool _sharing = false;

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _share(QrCode qr) async {
    final payload = widget.payload;
    final box = context.findRenderObject() as RenderBox;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    setState(() => _sharing = true);
    Directory? temporary;
    try {
      final bytes = await _png(qr);
      temporary = await (await getTemporaryDirectory()).createTemp(
        'ridesync-qr-',
      );
      final file = await File('${temporary.path}/RideSync.png')
          .writeAsBytes(bytes);
      if (!mounted || payload != widget.payload) return;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'image/png')],
          title: widget.label,
          sharePositionOrigin: anchor,
        ),
      );
    } on Object {
      _message('Could not share this image. Try copying the link or code.');
    } finally {
      if (mounted) setState(() => _sharing = false);
      try {
        await temporary?.delete(recursive: true);
      } on FileSystemException {
        // The OS can clear the app’s temporary cache later.
      }
    }
  }

  // Paint a crisp PNG with square modules and a four-module quiet zone.
  Future<Uint8List> _png(QrCode qr) async {
    final modules = qr.moduleCount;
    final scale = (1024 / (modules + 8)).floor();
    final edge = (modules + 8) * scale;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(Colors.white, BlendMode.src);
    canvas.translate(4.0 * scale, 4.0 * scale);
    QrPainter.withQr(
      qr: qr,
      gapless: true,
    ).paint(canvas, Size.square((modules * scale).toDouble()));
    final picture = recorder.endRecording();
    final image = await picture.toImage(edge, edge);
    picture.dispose();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return Uint8List.sublistView(bytes!);
    } finally {
      image.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final qr = QrValidator.validate(
      data: widget.payload,
      errorCorrectionLevel: QrErrorCorrectLevel.M,
    ).qrCode;
    if (qr == null) {
      return const Text('Too long for a QR. Copy the link or code instead.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: LayoutBuilder(
              builder: (context, bounds) {
                // Align cells to physical pixels. Dense invites are hard to
                // scan when a row of cells is resampled at fractional sizes.
                final density = MediaQuery.devicePixelRatioOf(context);
                final count = qr.moduleCount + 8;
                final unit =
                    (bounds.maxWidth * density / count).floor() / density;
                return Center(
                  child: QrImageView.withQr(
                    qr: qr,
                    size: count * unit,
                    padding: EdgeInsets.all(4 * unit),
                    backgroundColor: Colors.white,
                    semanticsLabel: widget.label,
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(widget.hint, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _sharing ? null : () => _share(qr),
          icon: const Icon(Icons.share_outlined),
          label: Text(_sharing ? 'Preparing QR…' : 'Share QR'),
        ),
      ],
    );
  }
}

class CopyShareLink extends StatelessWidget {
  const CopyShareLink({super.key, required this.url});
  final Uri url;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.copy_outlined, size: 18),
    label: const Text('Copy link'),
    onPressed: () async {
      String result;
      try {
        await Clipboard.setData(ClipboardData(text: url.toString()));
        result = 'Link copied.';
      } on Object {
        result = 'Could not copy. Share the QR instead.';
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result)));
      }
    },
  );
}
