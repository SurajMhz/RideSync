// Recorded rides: the numbers (RideStats) and the files they come from.
// RideRecorder writes a file while riding, RideHistoryScreen lists them.
// Rides stay in the app's private storage and are never sent anywhere unless
// the rider shares one.
import 'dart:io';
import 'dart:isolate';

import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';

class RidePoint {
  const RidePoint(this.atMs, this.latitude, this.longitude, this.speed);

  final int atMs;
  final double latitude;
  final double longitude;

  /// Metres per second, as reported by GPS.
  final double speed;

  /// One line in a ride file.
  String get line => '$atMs,$latitude,$longitude,${speed.toStringAsFixed(1)}';

  static RidePoint? parse(String line) {
    final parts = line.split(',');
    if (parts.length != 4) return null;
    final at = int.tryParse(parts[0]);
    final numbers = parts.skip(1).map(double.tryParse).toList();
    if (at == null || numbers.contains(null)) return null;
    return RidePoint(at, numbers[0]!, numbers[1]!, numbers[2]!);
  }

  double metersTo(RidePoint other) => Geolocator.distanceBetween(
    latitude,
    longitude,
    other.latitude,
    other.longitude,
  );
}

class RideStats {
  double meters = 0;
  int movingMs = 0;
  double topSpeed = 0;
  RidePoint? last;

  double get averageSpeed => movingMs == 0 ? 0 : meters * 1000 / movingMs;

  /// Returns whether [point] counts. GPS wanders while a bike stands still, so
  /// a point only counts once it is clearly somewhere else.
  bool add(RidePoint point, {double accuracy = 0}) {
    final from = last;
    if (from != null) {
      final step = from.metersTo(point);
      final elapsed = point.atMs - from.atMs;
      if (step < 10 || step < accuracy || elapsed <= 0) return false;
      final speed = step * 1000 / elapsed;
      if (speed > 100) return false; // A GPS jump, not a bike.
      meters += step;
      // A long stop before this step makes it slow, which leaves it out here.
      if (speed >= 1) movingMs += elapsed;
      if (point.speed > topSpeed) topSpeed = point.speed;
    }
    last = point;
    return true;
  }
}

class SavedRide {
  const SavedRide(this.file, this.startedAt, this.stats);

  final File file;
  final DateTime startedAt;
  final RideStats stats;
}

class RideLog {
  const RideLog();

  Future<Directory> _folder() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/rides')
          .create(recursive: true);

  /// Points are added while riding, so a ride survives the app being closed.
  Future<File> create(DateTime startedAt) async =>
      File('${(await _folder()).path}/${startedAt.millisecondsSinceEpoch}.csv');

  /// Newest first. [recording] is left out because it isn't finished yet.
  Future<List<SavedRide>> list({File? recording}) async {
    final path = (await _folder()).path;
    final skip = recording?.path;
    return Isolate.run(() => readRides(Directory(path), skip: skip));
  }

  Future<void> delete(SavedRide ride) => ride.file.delete();
}

// shortcut: reads every ride file to build the list, store summaries once a
// rider has hundreds of rides and the history opens slowly.
List<SavedRide> readRides(Directory folder, {String? skip}) {
  final rides = <SavedRide>[];
  for (final file in folder.listSync().whereType<File>()) {
    final name = file.uri.pathSegments.last;
    final started = int.tryParse(name.replaceFirst('.csv', ''));
    if (started == null || name == skip?.split(RegExp(r'[/\\]')).last) continue;
    final stats = RideStats();
    try {
      readPoints(file).forEach(stats.add);
    } on FileSystemException {
      continue;
    }
    if (stats.meters == 0) continue;
    rides.add(
      SavedRide(file, DateTime.fromMillisecondsSinceEpoch(started), stats),
    );
  }
  return rides..sort((a, b) => b.startedAt.compareTo(a.startedAt));
}

/// Skips a last line that was cut off when the app was closed.
Iterable<RidePoint> readPoints(File file) =>
    file.readAsLinesSync().map(RidePoint.parse).nonNulls;

/// GPX is what Strava, Komoot and other ride apps import.
String gpx(Iterable<RidePoint> points) => [
  '<?xml version="1.0" encoding="UTF-8"?>',
  '<gpx version="1.1" creator="RideSync" xmlns="http://www.topografix.com/GPX/1/1">',
  '<trk><trkseg>',
  for (final point in points)
    '<trkpt lat="${point.latitude}" lon="${point.longitude}"><time>'
        '${DateTime.fromMillisecondsSinceEpoch(point.atMs, isUtc: true).toIso8601String()}'
        '</time></trkpt>',
  '</trkseg></trk>',
  '</gpx>',
].join('\n');

String kilometers(double meters) => '${(meters / 1000).toStringAsFixed(1)} km';

String kmPerHour(double metersPerSecond) =>
    '${(metersPerSecond * 3.6).round()} km/h';

String rideTime(int milliseconds) {
  final minutes = milliseconds ~/ 60000;
  return minutes < 60
      ? '$minutes min'
      : '${minutes ~/ 60} h ${minutes % 60} min';
}
