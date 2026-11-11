import '../../obd/obd_session.dart';

/// Integrates consecutive measured speeds; never extrapolates through outages.
class SpeedDistanceAccumulator {
  SpeedDistanceAccumulator({this.maximumGap = const Duration(seconds: 15)});

  final Duration maximumGap;
  ObdReading? _previous;

  void reset() => _previous = null;

  double add(ObdReading? reading, {required DateTime now}) {
    final speed = reading?.value;
    if (reading == null ||
        speed == null ||
        !speed.isFinite ||
        speed < 0 ||
        speed > 300 ||
        reading.unit != 'km/h' ||
        reading.error != null ||
        reading.failure != null ||
        reading.unsupported ||
        reading.supportUnknown ||
        now.difference(reading.timestamp) > maximumGap ||
        reading.timestamp.isAfter(now)) {
      reset();
      return 0;
    }
    final previous = _previous;
    if (previous != null && !reading.timestamp.isAfter(previous.timestamp)) {
      return 0; // Repeated notifications and out-of-order samples add no distance.
    }
    _previous = reading;
    if (previous == null) return 0;
    final elapsed = reading.timestamp.difference(previous.timestamp);
    if (elapsed > maximumGap) return 0;
    // Trapezoidal integration: average km/h * elapsed hours = kilometres.
    return (previous.value! + speed) /
        2 *
        elapsed.inMicroseconds /
        Duration.microsecondsPerHour;
  }
}
