// All three ways to enter an invite return it to Home for confirmation.

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'ride_invite.dart';

class ScanRideScreen extends StatefulWidget {
  const ScanRideScreen({super.key});

  @override
  State<ScanRideScreen> createState() => _ScanRideScreenState();
}

class _ScanRideScreenState extends State<ScanRideScreen> {
  bool _readingImage = false;
  bool _finished = false;
  bool _manual = false;
  String _input = '';
  String? _error;

  void _showManualEntry(bool manual) {
    setState(() {
      _manual = manual;
      _input = '';
      _error = null;
    });
  }

  void _returnInvite(RideInvite invite) {
    if (_finished || ModalRoute.of(context)?.isCurrent != true) return;
    _finished = true;
    Navigator.pop(context, invite);
  }

  void _continue() {
    final invite = RideInvite.tryParse(_input);
    if (invite == null) {
      setState(() => _error = 'Check the full code or link.');
      return;
    }
    _returnInvite(invite);
  }

  void _readCodes(BarcodeCapture? capture) {
    if (!mounted ||
        _finished ||
        _manual ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final codes = capture?.barcodes
        .where((code) => code.format == BarcodeFormat.qrCode)
        .map((code) => code.rawValue)
        .whereType<String>()
        .toSet();
    final invite = codes != null && codes.length == 1
        ? RideInvite.tryParse(codes.single)
        : null;
    if (invite == null) {
      setState(() => _error = 'Show one complete RideSync invite QR code.');
      return;
    }
    _returnInvite(invite);
  }

  Future<void> _openImage() async {
    if (_readingImage || _finished) return;
    setState(() {
      _readingImage = true;
      _error = null;
    });
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['png', 'jpg', 'jpeg'],
      );
      if (file == null || !mounted) return;
      final path = file.path;
      if (path == null) throw const FormatException();
      _readCodes(
        await MobileScannerPlatform.instance.analyzeImage(
          path,
          formats: const [BarcodeFormat.qrCode],
        ),
      );
    } on Object {
      if (mounted) {
        setState(() => _error = 'Choose a clear PNG or JPEG of the ride QR.');
      }
    } finally {
      if (mounted && !_finished) setState(() => _readingImage = false);
    }
  }

  Widget _codeEntry(ThemeData theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Type the code or paste the invite from your host.',
        style: theme.textTheme.bodyLarge,
      ),
      const SizedBox(height: 24),
      TextField(
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        obscureText: true,
        style: theme.textTheme.bodyLarge,
        onChanged: (value) {
          _input = value;
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          labelText: 'Private invite',
          errorText: _error,
          errorMaxLines: 3,
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(onPressed: _continue, child: const Text('Continue')),
    ],
  );

  Widget _cameraError(BuildContext context, MobileScannerException error) {
    final theme = Theme.of(context);
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Text(
            denied
                ? 'Allow camera access in Settings to scan.'
                : 'Camera unavailable. Use a code or image.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge,
          ),
        ),
      ),
    );
  }

  Widget _scanner(ThemeData theme, double height) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Scan the host’s QR code while parked.',
        style: theme.textTheme.bodyLarge,
      ),
      const SizedBox(height: 16),
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height * 0.5),
        child: AspectRatio(
          aspectRatio: 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: MobileScanner(
              tapToFocus: true,
              onDetect: (capture) {
                if (!_readingImage) _readCodes(capture);
              },
              errorBuilder: _cameraError,
            ),
          ),
        ),
      ),
      if (_error != null) ...[
        const SizedBox(height: 16),
        Semantics(
          liveRegion: true,
          child: Text(
            _error!,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      ],
      const SizedBox(height: 24),
      OutlinedButton(
        onPressed: _readingImage ? null : () => _showManualEntry(true),
        child: const Text('Enter code'),
      ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: _readingImage ? null : _openImage,
        child: Text(_readingImage ? 'Reading image…' : 'Open QR image'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope<RideInvite>(
      canPop: !_manual,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _manual) _showManualEntry(false);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(_manual ? 'Enter code' : 'Join ride')),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 384),
                  // Unmount the scanner while typing so the camera is released.
                  child: _manual
                      ? _codeEntry(theme)
                      : _scanner(theme, constraints.maxHeight),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
