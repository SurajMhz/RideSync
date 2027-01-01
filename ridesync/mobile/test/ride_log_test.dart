// Checks lib/features/solo/ride_log.dart: distance and time from GPS points,
// and that a ride file survives the app being closed mid-write.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ridesync/features/solo/ride_log.dart';

/// Riding north; 0.001 degrees of latitude is about 111 m.
RidePoint _at(int seconds, double latitude, [double speed = 10]) =>
    RidePoint(seconds * 1000, latitude, 85, speed);

void main() {
  test('distance, moving time and speed ignore stops and GPS noise', () {
    final stats = RideStats()
      ..add(_at(0, 27))
      ..add(_at(10, 27.001));
    expect(stats.meters, closeTo(111, 1));
    expect(stats.averageSpeed, closeTo(11.1, 0.1));

    expect(stats.add(_at(20, 27.00105)), false, reason: 'standing still');
    expect(
      stats.add(_at(21, 27.0012), accuracy: 28),
      false,
      reason: 'within the GPS error',
    );
    expect(stats.add(_at(22, 28)), false, reason: 'an impossible jump');

    // Ten minutes at a cafe, then on again.
    stats
      ..add(_at(610, 27.0012))
      ..add(_at(620, 27.0022, 12));
    expect(stats.movingMs, 20000);
    expect(stats.topSpeed, 12);
    expect(stats.meters, closeTo(244, 2));
  });

  test('reads rides back, newest first, without broken or empty files', () {
    final folder = Directory.systemTemp.createTempSync('ride-log-');
    addTearDown(() => folder.deleteSync(recursive: true));
    void write(String name, String text) =>
        File('${folder.path}/$name').writeAsStringSync(text);
    final ride = [_at(0, 27), _at(10, 27.001)].map((p) => p.line).join('\n');
    write('1000.csv', '$ride\n20000,27.0');
    write('2000.csv', ride);
    write('3000.csv', _at(0, 27).line);
    write('4000.csv', ride);
    write('notes.txt', 'x');

    final rides = readRides(folder, skip: '${folder.path}/4000.csv');
    expect(rides.map((r) => r.startedAt.millisecondsSinceEpoch), [2000, 1000]);
    expect(rides.last.stats.meters, closeTo(111, 1));
    expect(
      gpx(readPoints(rides.last.file)),
      contains('<trkpt lat="27.001" lon="85.0"><time>1970-01-01T00:00:10.000Z'),
    );
  });
}
