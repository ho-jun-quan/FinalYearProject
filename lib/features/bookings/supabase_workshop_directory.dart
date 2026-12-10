import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../auth/supabase_account_api.dart';
import 'bookings.dart';

abstract interface class WorkshopDirectory {
  Future<List<Workshop>> list();
  void close();
}

class UnavailableWorkshopDirectory implements WorkshopDirectory {
  const UnavailableWorkshopDirectory();

  @override
  Future<List<Workshop>> list() async =>
      throw const AccountServiceUnavailableException(
        'The workshop directory is unavailable. Please try again later.',
      );

  @override
  void close() {}
}

/// Uses the portal's existing public SELECT policy for Active workshops.
/// Only directory fields and the mobile publishable key enter this request.
class SupabaseWorkshopDirectory implements WorkshopDirectory {
  SupabaseWorkshopDirectory(this.config, {http.Client? client})
    : _client = client ?? http.Client();

  final SupabaseAccountConfig config;
  final http.Client _client;

  @override
  Future<List<Workshop>> list() async {
    final workshops = <Workshop>[];
    const pageSize = 200;
    var offset = 0;
    try {
      while (true) {
        final endpoint = config.url
            .resolve('/rest/v1/workshop_profiles')
            .replace(
              queryParameters: {
                'select': 'workshopID,businessName,address,latitude,longitude,opening_time,closing_time,slot_capacity',
                'accountStatus': 'eq.Active',
                'booking_enabled': 'eq.true',
                'order': 'businessName.asc,workshopID.asc',
                'limit': '$pageSize',
                'offset': '$offset',
              },
            );
        final request = http.Request('GET', endpoint)
          ..followRedirects = false
          ..headers.addAll({
            'apikey': config.publishableKey,
            'Accept': 'application/json',
          });
        final response = await (() async {
          final streamed = await _client.send(request);
          return http.Response.fromStream(streamed);
        })().timeout(const Duration(seconds: 20));
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw const AccountServiceUnavailableException(
            'The workshop directory is unavailable. Please try again later.',
          );
        }
        final rows = jsonDecode(response.body);
        if (rows is! List) throw const FormatException('Invalid workshop list');
        for (final raw in rows) {
          if (raw is! Map<String, dynamic>) {
            throw const FormatException('Invalid workshop');
          }
          final id = raw['workshopID'];
          final name = raw['businessName'];
          final address = raw['address'];
          if (id is! String ||
              id.isEmpty ||
              name is! String ||
              address is! String) {
            throw const FormatException('Invalid workshop fields');
          }
          final latitude = (raw['latitude'] as num?)?.toDouble();
          final longitude = (raw['longitude'] as num?)?.toDouble();
          final validLocation =
              latitude != null &&
              longitude != null &&
              latitude.isFinite &&
              longitude.isFinite &&
              latitude.abs() <= 90 &&
              longitude.abs() <= 180;
          workshops.add(
            Workshop(
              id: id,
              name: name,
              address: address,
              latitude: validLocation ? latitude : null,
              longitude: validLocation ? longitude : null,
              openingTime: raw['opening_time'] as String? ?? '09:00',
              closingTime: raw['closing_time'] as String? ?? '18:00',
              slotCapacity: (raw['slot_capacity'] as num?)?.toInt() ?? 2,
              timeZone: const String.fromEnvironment(
                'WORKSHOP_TIME_ZONE',
                defaultValue: 'Asia/Kuala_Lumpur',
              ),
            ),
          );
        }
        if (rows.length < pageSize) return workshops;
        offset += rows.length;
      }
    } on TimeoutException {
      throw const AccountServiceUnavailableException(
        'Loading workshops timed out. Check your connection and try again.',
      );
    } on http.ClientException {
      throw const AccountServiceUnavailableException(
        'Could not load registered workshops. Check your connection and try again.',
      );
    } on FormatException {
      throw const AccountServiceUnavailableException(
        'The workshop directory returned an invalid response. Please try again.',
      );
    } on TypeError {
      throw const AccountServiceUnavailableException(
        'The workshop directory returned an invalid response. Please try again.',
      );
    }
  }

  @override
  void close() => _client.close();
}
