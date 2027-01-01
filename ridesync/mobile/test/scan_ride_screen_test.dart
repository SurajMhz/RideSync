import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:ridesync/features/invites/ride_invite.dart';
import 'package:ridesync/features/invites/scan_ride_screen.dart';
import 'package:ridesync/ride_theme.dart';

const _code = 'AbCdEfGhIjKlMnOpQrSt_-';
const _nearby =
    'ridesync://nearby/v2#'
    'WyJyMSIsWyJob3N0IiwiWVhSbGMzUnJaWGxtY205dFlYSnBaR1Z6YjIxbGIyNWxhVzUyYVhSbGMz'
    'Zz0iXSxudWxsLCJNVEl6TkRVMk56ZzVNSFJsYzNSelpXTnlaWFJoYkhCb1lXSmxkR0ZpWTJRPSJd';

// Replace only the hardware. MobileScanner still owns its actual lifecycle.
class _Camera extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture>.broadcast();
  bool denied = false;

  @override
  Stream<BarcodeCapture> get barcodesStream => captures.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    if (denied) {
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      );
    }
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(640, 480),
    );
  }

  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  late _Camera camera;
  RideInvite? result;

  setUp(() {
    final original = MobileScannerPlatform.instance;
    // The scanner serializes starts and stops across platform instances.
    MobileScannerController.resetPlatformSessionOwner();
    result = null;
    camera = _Camera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() async {
      MobileScannerController.resetPlatformSessionOwner();
      MobileScannerPlatform.instance = original;
      await camera.captures.close();
    });
  });

  Future<void> openScanner(
    WidgetTester tester, {
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: rideTheme(brightness),
        navigatorKey: navigator,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    unawaited(
      navigator.currentState!
          .push<RideInvite>(
            MaterialPageRoute(builder: (_) => const ScanRideScreen()),
          )
          .then<void>((invite) => result = invite),
    );
    await tester.pumpAndSettle();
    expect(find.text('Enter code').hitTestable(), findsOneWidget);
  }

  Future<void> enterManually(WidgetTester tester, String text) async {
    await tester.tap(find.text('Enter code'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    expect(find.text('Continue').hitTestable(), findsOneWidget);
  }

  testWidgets('camera denial leaves both alternatives usable at large type', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    camera.denied = true;
    await openScanner(tester, scale: 1.5, brightness: Brightness.dark);
    expect(find.text('Open QR image').hitTestable(), findsOneWidget);
    await enterManually(tester, 'invalid');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration?.errorText,
      isNotEmpty,
    );
    await tester.enterText(find.byType(TextField), '  $_code  ');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(result?.value, _code);
  });

  testWidgets('a pasted web link returns its server only on Continue', (
    tester,
  ) async {
    await openScanner(tester);
    await enterManually(tester, 'https://ride.example/#ride=$_code');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(result?.server, Uri.parse('wss://ride.example'));
    expect(result?.value, _code);
  });

  testWidgets('a pasted Nearby invite keeps the complete payload', (
    tester,
  ) async {
    await openScanner(tester);
    await enterManually(tester, _nearby);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(result?.nearby?.sessionId, 'r1');
    expect(result?.value, _nearby);
  });

  testWidgets('Back from manual entry resumes scanning without joining', (
    tester,
  ) async {
    await openScanner(tester);
    expect(camera.captures.hasListener, isTrue);
    await enterManually(tester, 'unfinished');
    expect(find.byType(MobileScanner), findsNothing);
    // MobileScanner cancels its native stream asynchronously after disposal.
    // Let that future complete outside the widget test’s fake clock.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(camera.captures.hasListener, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(MobileScanner), findsOneWidget);
    expect(camera.captures.hasListener, isTrue);
    camera.captures.add(
      const BarcodeCapture(
        barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: _code)],
      ),
    );
    await tester.pumpAndSettle();
    expect(result?.value, _code);
  });
}
