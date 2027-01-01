import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ridesync/features/home/home_screen.dart';
import 'package:ridesync/features/solo/solo_ride_screen.dart';
import 'package:ridesync/features/ride_lobby/ride_lobby_screen.dart';
import 'package:ridesync/features/ride_player/ride_player_screen.dart';
import 'package:ridesync/ride_theme.dart';

import 'support/ride_fixture.dart';

void main() {
  Future<RideFixture> open(
    WidgetTester tester, {
    RideFixture? data,
    double scale = 1,
  }) async {
    final fixture = data ?? RideFixture();
    await fixture.init();
    addTearDown(fixture.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: rideTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: HomeScreen(
          controller: fixture.controller,
          library: fixture.library,
          recorder: fixture.recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return fixture;
  }

  Future<void> press(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'first launch fits ride actions on a small phone without the library',
    (tester) async {
      await open(tester, scale: 1.35);
      for (final action in ['Create ride', 'Join ride', 'Ride solo']) {
        expect(find.text(action).hitTestable(), findsOneWidget);
      }
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('Ride server'), findsNothing);
      await press(tester, find.byTooltip('More options'));
      expect(find.text('Ride history').hitTestable(), findsOneWidget);
      expect(find.text('Share app').hitTestable(), findsOneWidget);
      expect(find.text('Ride server').hitTestable(), findsOneWidget);
      expect(find.text('Prepare backup').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'song picks follow the rider into setup and solo without starting playback',
    (tester) async {
      final f = await open(tester);
      await press(tester, find.byTooltip('Music library'));
      await press(tester, find.text('First Light'));
      await press(tester, find.text('Done'));
      await press(tester, find.text('Create ride'));
      expect(find.text('2 songs').hitTestable(), findsOneWidget);
      expect(find.text('Create nearby ride').hitTestable(), findsOneWidget);
      expect(find.text('Backup descriptor'), findsNothing);
      await press(tester, find.text('Online'));
      expect(find.text('Ride server').hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(tester, find.text('Ride solo'));
      expect(find.byType(SoloRideScreen), findsOneWidget);
      expect(f.library.solo.length, 2);
      expect(f.library.soloTrack?.title, 'Switchbacks');
      expect(f.controller.state.audioState.isPlaying, isFalse);
    },
  );

  testWidgets(
    'empty library links to import while GPS-only solo is still available',
    (tester) async {
      await open(tester, data: RideFixture(titles: []));
      await press(tester, find.text('Create ride'));
      await press(tester, find.text('Choose songs'));
      expect(find.text('Add songs').hitTestable(), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(tester, find.text('Ride solo'));
      expect(find.text('Record this ride').hitTestable(), findsOneWidget);
      expect(find.text('Choose songs').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'an active ride replaces competing actions and returns to its lobby',
    (tester) async {
      final f = await open(tester);
      f.controller.showGroup();
      await tester.pumpAndSettle();
      expect(find.text('Create ride'), findsNothing);
      await press(tester, find.text('Return to ride'));
      expect(find.byType(RideLobbyScreen), findsOneWidget);
    },
  );

  testWidgets(
    'solo keeps recording in reach and reveals directions on demand',
    (tester) async {
      await open(tester);
      await press(tester, find.text('Ride solo'));
      expect(find.text('Record this ride').hitTestable(), findsOneWidget);
      expect(find.text('Directions'), findsNothing);
      final tools = find.text('Ride tools');
      await tester.scrollUntilVisible(tools, 120);
      await tester.pumpAndSettle();
      await press(tester, tools);
      await tester.ensureVisible(find.text('Directions'));
      await tester.pumpAndSettle();
      expect(find.text('Directions').hitTestable(), findsOneWidget);
      expect(find.text('Share my location'), findsOneWidget);
      expect(find.text('Ride history'), findsOneWidget);
    },
  );

  testWidgets('opening the mini player keeps the existing solo queue', (
    tester,
  ) async {
    final f = await open(tester);
    await f.library.prepareSolo([f.tracks.last]);
    await tester.pumpAndSettle();
    await press(tester, find.text('Blue Hour'));
    expect(find.byType(SoloRideScreen), findsOneWidget);
    expect(f.library.solo.length, 1);
    expect(f.library.soloTrack?.title, 'Blue Hour');
    await press(tester, find.byTooltip('Choose songs'));
    expect(find.text('1 of 3 selected'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(f.library.solo.length, 1);
  });

  testWidgets('opening a recording does not allow an unreachable GPS session', (
    tester,
  ) async {
    final f = RideFixture();
    f.recorder.recording = true;
    await open(tester, data: f);
    expect(find.text('Create ride'), findsNothing);
    await press(tester, find.text('Back to recording'));
    expect(find.text('Finish recording'), findsOneWidget);
  });

  testWidgets(
    'failed creation shows progress and keeps the backup ready to retry',
    (tester) async {
      final f = await open(tester);
      await press(tester, find.text('Create ride'));
      await press(tester, find.text('Backup host'));
      await tester.enterText(find.byType(TextField), 'descriptor');
      final submit = find.text('Create nearby ride');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('Creating ride…'), findsOneWidget);
      f.controller.creating.completeError(StateError('Try again'));
      await tester.pumpAndSettle();
      await press(tester, find.text('Create ride'));
      if (find.byType(TextField).evaluate().isEmpty) {
        await press(tester, find.text('Backup host'));
      }
      expect(find.text('descriptor'), findsOneWidget);
    },
  );

  testWidgets(
    'group controls remain readable at narrow width and enlarged text',
    (tester) async {
      final f = RideFixture();
      await f.init();
      addTearDown(f.dispose);
      f.controller.showGroup();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: rideTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
          home: RidePlayerScreen(controller: f.controller),
        ),
      );
      expect(find.text('Group controls').hitTestable(), findsOneWidget);
      expect(find.text('Play').hitTestable(), findsOneWidget);
      expect(find.text('Next').hitTestable(), findsOneWidget);
      expect(tester.getSize(find.text('Play')).height, lessThan(48));
      expect(tester.takeException(), isNull);
    },
  );
}
