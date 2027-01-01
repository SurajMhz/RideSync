// Start here: the first code that runs when the app opens. It creates the main
// parts of the app once, connects them and then shows RideSyncApp (app.dart).
//
// "await" waits for slow work without freezing the phone. "unawaited" starts the
// work and does not wait for it.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app.dart';
import 'core/audio/just_audio_engine.dart';
import 'core/audio/ride_audio_handler.dart';
import 'core/ride/ride_controller.dart';
import 'features/library/library_controller.dart';
import 'features/library/solo_queue.dart';
import 'features/library/track_repository.dart';
import 'features/solo/ride_recorder.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  late final RideController controller;
  final repository = TrackRepository();
  final engine = JustAudioEngine(roomTimeMs: () => controller.roomTimeMs());
  final library = LibraryController(repository, engine, SoloMemory());
  final audioHandler = await RideAudioHandler.initialize(
    engine: engine,
    onGroupCommand: (action, {positionMs}) async {
      await controller.submitPlaybackAction(action, positionMs: positionMs);
    },
    isSolo: () => !library.groupActive,
    onSoloPrevious: library.previous,
  );
  controller = RideController(
    library: library,
    repository: repository,
    engine: engine,
    audioHandler: audioHandler,
  );
  unawaited(controller.recoverOnlineDepartures());
  await controller.refreshLibrary();
  await library.restoreSolo();
  runApp(
    RideSyncApp(
      controller: controller,
      library: library,
      engine: engine,
      audioHandler: audioHandler,
      recorder: RideRecorder(),
    ),
  );
}
