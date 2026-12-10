import 'dart:convert';

import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/bookings/supabase_workshop_directory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _row = {
  'workshopID': '10000000-0000-4000-8000-000000000001',
  'businessName': 'Existing workshop',
  'address': 'Town',
  'latitude': 3.0,
  'longitude': 101.0,
};

void main() {
  SupabaseWorkshopDirectory directory(
    Future<http.Response> Function(http.Request) handler,
  ) {
    final result = SupabaseWorkshopDirectory(
      SupabaseAccountConfig(
        url: 'https://project.supabase.co',
        publishableKey: 'sb_publishable_test_client_key',
      ),
      client: MockClient(handler),
    );
    addTearDown(result.close);
    return result;
  }

  test(
    'reads only public directory fields through the existing REST policy',
    () async {
      final api = directory((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/rest/v1/workshop_profiles');
        expect(
          request.url.queryParameters['select'],
          'workshopID,businessName,address,latitude,longitude',
        );
        expect(request.url.queryParameters['accountStatus'], 'eq.Active');
        expect(request.url.queryParameters['booking_enabled'], 'eq.true');
        expect(request.headers['apikey'], 'sb_publishable_test_client_key');
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.followRedirects, isFalse);
        expect(request.body, isEmpty);
        return http.Response(jsonEncode([_row]), 200);
      });
      final workshop = (await api.list()).single;
      expect(workshop.id, _row['workshopID']);
      expect(workshop.name, 'Existing workshop');
      expect(workshop.latitude, 3.0);
    },
  );

  test('loads subsequent pages without depending on a booking RPC', () async {
    var calls = 0;
    final api = directory((request) async {
      calls++;
      final offset = request.url.queryParameters['offset'];
      expect(offset, calls == 1 ? '0' : '200');
      return http.Response(
        jsonEncode(calls == 1 ? List.generate(200, (_) => _row) : [_row]),
        206,
      );
    });
    expect(await api.list(), hasLength(201));
    expect(calls, 2);
  });

  test('missing or invalid GPS does not prevent workshop selection', () async {
    final api = directory(
      (_) async => http.Response(
        jsonEncode([
          {..._row, 'latitude': null, 'longitude': null},
          {..._row, 'latitude': 91},
        ]),
        200,
      ),
    );
    final rows = await api.list();
    expect(rows, hasLength(2));
    expect(
      rows.every((row) => row.latitude == null && row.longitude == null),
      isTrue,
    );
  });

  for (final status in [302, 401, 403, 500, 503]) {
    test(
      'HTTP $status fails safely without exposing provider details',
      () async {
        final api = directory(
          (_) async => http.Response('private provider details', status),
        );
        await expectLater(
          api.list(),
          throwsA(
            isA<AccountServiceUnavailableException>().having(
              (error) => error.message,
              'message',
              isNot(contains('private provider')),
            ),
          ),
        );
      },
    );
  }
  for (final body in ['invalid json', '{}', '[null]', '[{"workshopID":1}]']) {
    test('invalid directory response fails safely: $body', () async {
      final api = directory((_) async => http.Response(body, 200));
      await expectLater(
        api.list(),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
    });
  }
}
