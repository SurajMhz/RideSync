import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ridesync/core/models/ride_snapshot.dart';
import 'package:ridesync/features/ride_lobby/ride_lobby_screen.dart';
import 'package:ridesync/ride_theme.dart';

import 'support/ride_fixture.dart';

void main() {
  Future<RideFixture> openLobby(
    WidgetTester tester, {
    bool ready = true,
    RideMode mode = RideMode.nearby,
    Brightness brightness = Brightness.light,
    double scale = 1,
  }) async {
    final fixture = RideFixture();
    await fixture.init();
    addTearDown(fixture.dispose);
    fixture.controller.showGroup(ready: ready, mode: mode);
    await tester.pumpWidget(
      MaterialApp(
        theme: rideTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: RideLobbyScreen(controller: fixture.controller),
      ),
    );
    await tester.pumpAndSettle();
    return fixture;
  }

  testWidgets('small phones keep the start action in reach while browsing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await openLobby(tester);

    final start = find.text('Start ride');
    expect(start.hitTestable(), findsOneWidget);
    final position = tester.getCenter(start);
    expect(find.text('First Light').hitTestable(), findsOneWidget);
    expect(find.text('Ready').hitTestable(), findsNWidgets(2));
    expect(find.text('Switchbacks'), findsNothing);

    final queue = find.text('Shared queue');
    await tester.scrollUntilVisible(queue, 100);
    await tester.pumpAndSettle();
    await tester.tap(queue);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Switchbacks'));
    await tester.pumpAndSettle();
    expect(find.text('Switchbacks').hitTestable(), findsOneWidget);
    expect(tester.getCenter(start), position);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online host can read the complete private code at large type', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final fixture = await openLobby(
      tester,
      mode: RideMode.online,
      brightness: Brightness.dark,
      scale: 1.5,
    );
    final code = find.text('1234567890abcdefghijkl');
    await tester.scrollUntilVisible(
      code,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(code.hitTestable(), findsOneWidget);
    expect(find.text('Start ride').hitTestable(), findsOneWidget);
    fixture.controller.showGroup(host: false, mode: RideMode.online);
    await tester.pumpAndSettle();
    expect(code, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('decline recovery disappears when the rider gets the song', (
    tester,
  ) async {
    final fixture = await openLobby(tester);
    fixture.controller.showGroup(ready: false, host: false, declined: true);
    await tester.pumpAndSettle();
    expect(find.text('Leave synced ride'), findsOneWidget);
    fixture.controller.showGroup(host: false);
    await tester.pumpAndSettle();
    expect(find.text('Leave synced ride'), findsNothing);
  });

  testWidgets('a missing file blocks start until the rider is ready', (
    tester,
  ) async {
    final fixture = await openLobby(tester, ready: false);
    final start = find.widgetWithText(FilledButton, 'Start ride');
    expect(find.text('Missing track').hitTestable(), findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNull);

    fixture.controller.showGroup();
    await tester.pumpAndSettle();
    expect(find.text('Missing track'), findsNothing);
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
  });

  testWidgets('required checks stay outside the collapsed ride tools', (
    tester,
  ) async {
    final fixture = await openLobby(tester);
    fixture.controller.needsOutputCheck = true;
    fixture.controller.showGroup(host: false, ready: false);
    await tester.pumpAndSettle();

    expect(find.text('Import files').hitTestable(), findsOneWidget);
    expect(find.text('Play sample').hitTestable(), findsOneWidget);
    expect(find.text('Switchbacks'), findsNothing);
  });

  testWidgets('host can show an invite without expanding the setup tools', (
    tester,
  ) async {
    final fixture = await openLobby(tester);
    expect(find.text('Share QR'), findsNothing);
    await tester.tap(find.text('Show ride QR'));
    await tester.pumpAndSettle();
    expect(find.text('Share QR'), findsOneWidget);
    expect(find.text('Play sample'), findsNothing);

    fixture.controller.showGroup(host: false);
    await tester.pumpAndSettle();
    expect(find.text('Share QR'), findsNothing);
    expect(find.text('Show ride QR'), findsNothing);

    final tools = find.text('Ride tools');
    await tester.ensureVisible(tools);
    await tester.pumpAndSettle();
    await tester.tap(tools);
    await tester.pumpAndSettle();
    expect(find.text('Play sample'), findsOneWidget);
  });
}
