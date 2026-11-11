import 'package:carcare_mobileapp/features/diagnostics/speed_distance.dart';
import 'package:carcare_mobileapp/obd/obd_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 11, 4);
  ObdReading speed(double value, int seconds) =>
      ObdReading(value, 'km/h', start.add(Duration(seconds: seconds)));

  test(
    'integrates varying speed using elapsed time and preserves sub-km distance',
    () {
      final distance = SpeedDistanceAccumulator();
      expect(distance.add(speed(60, 0), now: start), 0);
      expect(
        distance.add(
          speed(60, 10),
          now: start.add(const Duration(seconds: 10)),
        ),
        closeTo(1 / 6, 1e-10),
      );
      expect(
        distance.add(speed(0, 20), now: start.add(const Duration(seconds: 20))),
        closeTo(1 / 12, 1e-10),
      );
      expect(
        distance.add(speed(0, 30), now: start.add(const Duration(seconds: 30))),
        0,
      );
    },
  );

  test('duplicate and out-of-order samples do not double count distance', () {
    final distance = SpeedDistanceAccumulator();
    final now = start.add(const Duration(seconds: 10));
    distance.add(speed(60, 0), now: now);
    expect(distance.add(speed(60, 5), now: now), closeTo(1 / 12, 1e-10));
    expect(distance.add(speed(60, 5), now: now), 0);
    expect(distance.add(speed(90, 3), now: now), 0);
    expect(distance.add(speed(60, 10), now: now), closeTo(1 / 12, 1e-10));
  });

  test('invalid, unsupported and failed speed break continuity', () {
    final now = start.add(const Duration(seconds: 10));
    for (final bad in <ObdReading?>[
      null,
      ObdReading(null, 'km/h', start),
      ObdReading(60, 'km/h', start, error: 'NO DATA'),
      ObdReading(60, 'km/h', start, unsupported: true),
      ObdReading(60, 'km/h', start, supportUnknown: true),
      ObdReading(60, 'mph', start),
      speed(double.nan, 2),
      speed(double.infinity, 2),
      speed(-1, 2),
      speed(301, 2),
      speed(60, 11),
    ]) {
      final distance = SpeedDistanceAccumulator();
      distance.add(speed(60, 0), now: now);
      expect(distance.add(bad, now: now), 0);
      expect(distance.add(speed(60, 5), now: now), 0);
      expect(distance.add(speed(60, 10), now: now), closeTo(1 / 12, 1e-10));
    }
  });

  test('stale readings, long gaps and reconnects never extrapolate travel', () {
    final distance = SpeedDistanceAccumulator();
    distance.add(speed(100, 0), now: start);
    expect(
      distance.add(speed(100, 60), now: start.add(const Duration(seconds: 60))),
      0,
    );
    distance.reset();
    expect(
      distance.add(speed(100, 61), now: start.add(const Duration(seconds: 61))),
      0,
    );
    expect(
      distance.add(speed(100, 62), now: start.add(const Duration(seconds: 90))),
      0,
    );
    expect(
      distance.add(speed(100, 90), now: start.add(const Duration(seconds: 90))),
      0,
    );
  });
}
