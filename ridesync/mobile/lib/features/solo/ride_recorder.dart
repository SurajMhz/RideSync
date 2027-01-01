// Records a solo ride with GPS while the phone is locked. SoloRideScreen
// starts and stops it; RideLog holds the result. GPS is off at all other times.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'ride_log.dart';

/// The rider can only fix this in the phone's settings.
class LocationBlocked implements Exception {
  const LocationBlocked(this.message);
  final String message;
}

class RideRecorder extends ChangeNotifier {
  RideRecorder([this.log = const RideLog()]);

  final RideLog log;
  RideStats _stats = RideStats();
  File? _file;
  IOSink? _sink;
  StreamSubscription<Position>? _positions;
  Timer? _watch;
  DateTime? _heardAt;
  bool _busy = false;
  bool _writeFailed = false;

  RideStats get stats => _stats;
  File? get file => _file;
  bool get recording => _sink != null;
  bool get busy => _busy;

  /// Null while there is no recent GPS fix.
  double? speed;

  String? get problem => _writeFailed
      ? 'This phone could not save the ride. Check its free storage.'
      : recording && speed == null
      ? 'Waiting for GPS. Keep a clear view of the sky.'
      : null;

  Future<void> start() async {
    if (recording || _busy) return;
    _busy = true;
    notifyListeners();
    try {
      await requireLocation();
      final file = await log.create(DateTime.now());
      final sink = file.openWrite();
      _writeFailed = false;
      unawaited(
        sink.done.then<void>(
          (_) {},
          onError: (Object _) {
            _writeFailed = true;
            notifyListeners();
          },
        ),
      );
      _file = file;
      _sink = sink;
      _stats = RideStats();
      _listen();
      _watch = Timer.periodic(const Duration(seconds: 5), (_) => _checkGps());
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Returns false when nothing was worth saving.
  Future<bool> finish() async {
    final sink = _sink, file = _file;
    if (sink == null || file == null) return false;
    _watch?.cancel();
    _sink = null;
    _file = null;
    speed = null;
    notifyListeners();
    await _positions?.cancel();
    _positions = null;
    try {
      await sink.close();
    } on Object {
      _writeFailed = true;
    }
    final saved = _stats.meters > 0 && !_writeFailed;
    if (_stats.meters == 0 && await file.exists()) await file.delete();
    return saved;
  }

  void _listen() {
    _positions = Geolocator.getPositionStream(locationSettings: _settings)
        .listen(
          _add,
          // Usually location was switched off. _checkGps tries again.
          onError: (Object _) => _stopListening(),
          onDone: _stopListening,
        );
  }

  void _stopListening() {
    unawaited(_positions?.cancel());
    _positions = null;
    speed = null;
    notifyListeners();
  }

  void _checkGps() {
    final heard = _heardAt;
    if (speed != null &&
        (heard == null || DateTime.now().difference(heard).inSeconds >= 10)) {
      speed = null;
      notifyListeners();
    }
    if (_positions == null) _listen();
  }

  void _add(Position position) {
    final sink = _sink;
    if (sink == null || position.accuracy > 30) return;
    _heardAt = DateTime.now();
    speed = position.speed;
    final point = RidePoint(
      position.timestamp.millisecondsSinceEpoch,
      position.latitude,
      position.longitude,
      position.speed,
    );
    if (_stats.add(point, accuracy: position.accuracy)) {
      sink.writeln(point.line);
    }
    notifyListeners();
  }

  static LocationSettings get _settings => Platform.isAndroid
      ? AndroidSettings(
          // The phone's own GPS works without Google's location prompt.
          forceLocationManager: true,
          intervalDuration: const Duration(seconds: 2),
          // Android stops GPS in the background without a visible notification.
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Recording your ride',
            notificationText: 'Open RideSync to finish.',
            notificationChannelName: 'Ride recording',
            enableWakeLock: true,
            setOngoing: true,
          ),
        )
      : AppleSettings(
          activityType: ActivityType.otherNavigation,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: true,
          allowBackgroundLocationUpdates: true,
        );

  @override
  void dispose() {
    _watch?.cancel();
    unawaited(_positions?.cancel());
    unawaited(_sink?.close().catchError((Object _) {}));
    super.dispose();
  }
}

Future<Position> currentPosition() async {
  await requireLocation();
  const limit = Duration(seconds: 20);
  try {
    return await Geolocator.getCurrentPosition(
      locationSettings: Platform.isAndroid
          ? AndroidSettings(forceLocationManager: true, timeLimit: limit)
          : const LocationSettings(timeLimit: limit),
    );
  } on TimeoutException {
    throw StateError('Your location was not found. Try again outdoors.');
  }
}

/// Asks for precise location the first time it is needed.
Future<void> requireLocation() async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    throw StateError('Turn on location on this phone, then try again.');
  }
  var permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
  }
  if (permission == LocationPermission.deniedForever) {
    throw const LocationBlocked('Allow location for RideSync in settings.');
  }
  if (permission == LocationPermission.denied) {
    throw StateError('RideSync needs location for this. Nothing was recorded.');
  }
  if (await Geolocator.getLocationAccuracy() ==
      LocationAccuracyStatus.reduced) {
    throw const LocationBlocked('Allow precise location for RideSync.');
  }
}
