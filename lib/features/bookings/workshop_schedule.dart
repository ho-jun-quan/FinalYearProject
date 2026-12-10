import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:timezone/data/latest.dart' as time_data;
import 'package:timezone/timezone.dart' as tz;

import '../auth/auth_repository.dart';
import 'bookings.dart';

/// Generates complete, real one-hour intervals in the workshop's timezone.
/// The timezone package is already present through local notifications.
class WorkshopSchedule {
  static bool _initialized = false;

  static Future<WorkshopSlotDay> generate(
    Workshop workshop, {
    DateTime? day,
    DateTime? initialStart,
  }) async {
    if (!_initialized) {
      time_data.initializeTimeZones();
      _initialized = true;
    }
    late tz.Location location;
    try {
      location = tz.getLocation(workshop.timeZone);
    } catch (_) {
      throw const AuthException(
        'The workshop timezone is not configured correctly.',
      );
    }
    final hours = RegExp(r'^([01][0-9]|2[0-3]):([0-5][0-9])$');
    final opening = hours.firstMatch(workshop.openingTime);
    final closing = hours.firstMatch(workshop.closingTime);
    if (opening == null || closing == null || workshop.slotCapacity < 1) {
      throw const AuthException(
        'This workshop has not configured valid opening hours. Choose another workshop.',
      );
    }
    final openMinutes = int.parse(opening[1]!) * 60 + int.parse(opening[2]!);
    final closeMinutes = int.parse(closing[1]!) * 60 + int.parse(closing[2]!);
    final reference = tz.TZDateTime.from(
      initialStart ?? DateTime.now(),
      location,
    );
    var calendarDay = day == null
        ? DateTime.utc(reference.year, reference.month, reference.day)
        : DateTime.utc(day.year, day.month, day.day);
    if (day == null &&
        closeMinutes < openMinutes &&
        reference.hour * 60 + reference.minute < closeMinutes) {
      calendarDay = calendarDay.subtract(const Duration(days: 1));
    }
    final result = <WorkshopSlot>[];
    if (openMinutes == closeMinutes) {
      return WorkshopSlotDay(
        day: calendarDay,
        timeZone: workshop.timeZone,
        slots: result,
      );
    }
    var start = tz.TZDateTime(
      location,
      calendarDay.year,
      calendarDay.month,
      calendarDay.day,
      openMinutes ~/ 60,
      openMinutes % 60,
    );
    final endDay = closeMinutes < openMinutes
        ? calendarDay.add(const Duration(days: 1))
        : calendarDay;
    final close = tz.TZDateTime(
      location,
      endDay.year,
      endDay.month,
      endDay.day,
      closeMinutes ~/ 60,
      closeMinutes % 60,
    );
    final now = DateTime.now();
    while (!start.add(const Duration(hours: 1)).isAfter(close)) {
      final end = start.add(const Duration(hours: 1));
      final instant = start.toUtc();
      final digest = await Sha256().hash(
        utf8.encode('${workshop.id}:${instant.toIso8601String()}'),
      );
      final bytes = digest.bytes.take(16).toList();
      bytes[6] = (bytes[6] & 15) | 80;
      bytes[8] = (bytes[8] & 63) | 128;
      final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final id =
          '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
      result.add(
        WorkshopSlot(
          id: id,
          workshopId: workshop.id,
          startsAt: instant,
          endsAt: end.toUtc(),
          available: workshop.slotCapacity,
          capacity: workshop.slotCapacity,
          isPast: !instant.isAfter(now),
          timeZone: workshop.timeZone,
          localStartsAt: DateTime.utc(
            start.year,
            start.month,
            start.day,
            start.hour,
            start.minute,
          ),
          localEndsAt: DateTime.utc(
            end.year,
            end.month,
            end.day,
            end.hour,
            end.minute,
          ),
          utcOffsetMinutes: start.timeZoneOffset.inMinutes,
          scheduleDay: calendarDay,
        ),
      );
      start = end;
    }
    return WorkshopSlotDay(
      day: calendarDay,
      timeZone: workshop.timeZone,
      slots: result,
    );
  }
}
