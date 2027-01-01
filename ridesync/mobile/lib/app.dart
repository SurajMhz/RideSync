// Connects the app lifecycle, system theme and Home to the shared controllers.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/audio/just_audio_engine.dart';
import 'core/audio/ride_audio_handler.dart';
import 'core/ride/ride_controller.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_controller.dart';
import 'features/solo/ride_recorder.dart';
import 'ride_theme.dart';

class RideSyncApp extends StatefulWidget {
  const RideSyncApp({
    super.key,
    required this.controller,
    required this.library,
    required this.engine,
    required this.audioHandler,
    required this.recorder,
  });

  final RideController controller;
  final LibraryController library;
  final JustAudioEngine engine;
  final RideAudioHandler audioHandler;
  final RideRecorder recorder;

  @override
  State<RideSyncApp> createState() => _RideSyncAppState();
}

class _RideSyncAppState extends State<RideSyncApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The rider came back to the app, so check the connection and the earphones.
    if (state == AppLifecycleState.resumed) widget.controller.onResume();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RideSync',
      debugShowCheckedModeBanner: false,
      theme: rideTheme(Brightness.light),
      darkTheme: rideTheme(Brightness.dark),
      home: HomeScreen(
        controller: widget.controller,
        library: widget.library,
        recorder: widget.recorder,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.dispose();
    widget.library.dispose();
    widget.recorder.dispose();
    unawaited(widget.audioHandler.dispose());
    unawaited(widget.engine.dispose());
    super.dispose();
  }
}
