import 'dart:async';
import 'dart:convert';

import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Supabase endpoint configuration', () {
    const publicKey = 'sb_publishable_test_client_key';

    test('HTTPS remains the default and normalizes the project origin', () {
      final config = SupabaseAccountConfig(
        url: ' https://project.supabase.co/ ',
        publishableKey: publicKey,
      );
      expect(config.issuer, 'https://project.supabase.co');
      expect(
        config.accountEndpoint.toString(),
        'https://project.supabase.co/functions/v1/client-account',
      );
    });

    test('local HTTP is rejected without explicit opt-in', () {
      expect(
        () => SupabaseAccountConfig(
          url: 'http://127.0.0.1:54321',
          publishableKey: publicKey,
          allowLocalHttp: false,
        ),
        throwsA(isA<AuthException>()),
      );
    });

    for (final host in [
      'localhost',
      '127.0.0.1',
      '127.255.255.255',
      '[::1]',
      '10.0.2.2',
      '10.1.2.3',
      '172.16.0.1',
      '172.31.255.254',
      '192.168.1.2',
    ]) {
      test('debug local HTTP opt-in accepts $host', () {
        final config = SupabaseAccountConfig(
          url: 'http://$host:54321/',
          publishableKey: publicKey,
          allowLocalHttp: true,
        );
        expect(config.issuer, 'http://$host:54321');
        expect(
          config.accountEndpoint.toString(),
          'http://$host:54321/functions/v1/client-account',
        );
      });
    }

    for (final host in [
      'project.supabase.co',
      'workstation.local',
      'localhost.example.com',
      '8.8.8.8',
      '0.0.0.0',
      '169.254.1.1',
      '172.15.255.255',
      '172.32.0.1',
      '192.169.1.1',
      '192.168.1.999',
      '127.1',
      '2130706433',
      '010.0.0.1',
      '[::ffff:127.0.0.1]',
    ]) {
      test('HTTP opt-in rejects nonlocal or ambiguous host $host', () {
        expect(
          () => SupabaseAccountConfig(
            url: 'http://$host:54321',
            publishableKey: publicKey,
            allowLocalHttp: true,
          ),
          throwsA(isA<AuthException>()),
        );
      });
    }

    for (final url in [
      'http://user:password@127.0.0.1:54321',
      'http://@127.0.0.1:54321',
      'https://user:password@project.supabase.co',
      'https://@project.supabase.co',
      'http://127.0.0.1:54321/functions/v1',
      'http://127.0.0.1:54321?secret=value',
      'http://127.0.0.1:54321#fragment',
      'ftp://127.0.0.1:54321',
    ]) {
      test('opt-in rejects unsupported URL $url', () {
        expect(
          () => SupabaseAccountConfig(
            url: url,
            publishableKey: publicKey,
            allowLocalHttp: true,
          ),
          throwsA(isA<AuthException>()),
        );
      });
    }

    test('local HTTP opt-in never permits server keys', () {
      final serviceRoleKey =
          'header.${base64Url.encode(utf8.encode('{"role":"service_role"}'))}.signature';
      for (final key in ['sb_secret_test_server_key', serviceRoleKey]) {
        expect(
          () => SupabaseAccountConfig(
            url: 'http://10.0.2.2:54321',
            publishableKey: key,
            allowLocalHttp: true,
          ),
          throwsA(isA<AuthException>()),
        );
      }
    });
  });

  HttpSupabaseAccountApi gateway(
    Future<http.Response> Function(http.Request) handler,
  ) {
    final api = HttpSupabaseAccountApi(
      SupabaseAccountConfig(
        url: 'https://project.supabase.co',
        publishableKey: 'sb_publishable_test_client_key',
      ),
      client: MockClient(handler),
    );
    addTearDown(api.close);
    return api;
  }

  for (final status in [302, 408, 500, 502, 503, 504]) {
    test(
      'HTTP $status is service unavailability rather than session rejection',
      () async {
        final api = gateway((request) async {
          expect(request.followRedirects, isFalse);
          return http.Response('<html>private gateway response</html>', status);
        });
        await expectLater(
          api.call('refresh', {'refresh_token': 'remembered-token'}),
          throwsA(
            isA<AccountServiceUnavailableException>().having(
              (error) => error.message,
              'redacted message',
              isNot(contains('private gateway response')),
            ),
          ),
        );
      },
    );
  }

  test(
    'resend uses only the existing account Edge endpoint and public headers',
    () async {
      final api = gateway((request) async {
        expect(
          request.url.toString(),
          'https://project.supabase.co/functions/v1/client-account',
        );
        expect(request.method, 'POST');
        expect(request.headers['apikey'], 'sb_publishable_test_client_key');
        expect(request.headers.containsKey('Authorization'), isFalse);
        expect(jsonDecode(request.body), {
          'action': 'resend_verification',
          'email': 'owner@example.com',
        });
        return http.Response(
          jsonEncode({'ok': true, 'message': 'generic acceptance'}),
          202,
        );
      });
      expect(
        await api.call('resend_verification', {'email': 'owner@example.com'}),
        {'ok': true, 'message': 'generic acceptance'},
      );
    },
  );

  for (final function in ['client-bookings', 'client-data']) {
    test(
      '$function uses the same-project server-approved bearer path',
      () async {
        final action = function == 'client-data' ? 'read' : 'list';
        final api = gateway((request) async {
          expect(
            request.url.toString(),
            'https://project.supabase.co/functions/v1/$function',
          );
          expect(request.headers['Authorization'], 'Bearer approved-access');
          expect(jsonDecode(request.body), {'action': action});
          return http.Response('{"ok":true}', 200);
        });
        expect(
          await api.callFunction(
            function,
            action,
            {},
            accessToken: 'approved-access',
          ),
          {'ok': true},
        );
      },
    );
  }

  test(
    'password lockout preserves its server deadline and 15-minute guidance',
    () async {
      final deadline = DateTime.utc(2026, 12, 2, 10, 15);
      final api = gateway(
        (_) async => http.Response(
          jsonEncode({
            'error': {
              'code': 'account_locked',
              'locked_until': deadline.toIso8601String(),
            },
          }),
          429,
        ),
      );
      await expectLater(
        api.call('login', {
          'email': 'owner@example.com',
          'password': 'fixture',
        }),
        throwsA(
          isA<SupabaseAccountApiException>()
              .having((error) => error.lockedUntil, 'server deadline', deadline)
              .having(
                (error) => error.message,
                'lockout guidance',
                contains('15 minutes'),
              )
              .having(
                (error) => error.requiresEmailVerification,
                'not a verification failure',
                isFalse,
              ),
        ),
      );
    },
  );

  test(
    'protected gateway rejects arbitrary native or portal endpoint names',
    () async {
      final api = gateway(
        (request) async =>
            fail('Unsupported endpoints must never receive credentials.'),
      );
      for (final name in [
        'auth/v1/token',
        '../client-account',
        'https://portal.example.com/api',
      ]) {
        expect(
          () => api.callFunction(
            name,
            'login',
            {},
            accessToken: 'private-fixture-access',
          ),
          throwsArgumentError,
        );
      }
    },
  );

  test(
    'unverified account rejection is actionable and invalidates a session',
    () async {
      final api = gateway(
        (_) async => http.Response(
          jsonEncode({
            'error': {
              'code': 'EMAIL_NOT_VERIFIED',
              'message': 'private provider details',
            },
          }),
          403,
        ),
      );
      await expectLater(
        api.call('login', {'email': 'owner@example.com', 'password': 'secret'}),
        throwsA(
          isA<SupabaseAccountApiException>()
              .having(
                (error) => error.requiresEmailVerification,
                'verification required',
                isTrue,
              )
              .having(
                (error) => error.invalidSession,
                'invalid session',
                isTrue,
              )
              .having(
                (error) => error.message,
                'safe message',
                contains('link in your email'),
              )
              .having(
                (error) => error.message,
                'provider details redacted',
                isNot(contains('private')),
              ),
        ),
      );
    },
  );

  test(
    'resend throttling preserves its code and shows the minimum cooldown',
    () async {
      final api = gateway(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': 'RESEND_RATE_LIMITED'},
          }),
          429,
        ),
      );
      await expectLater(
        api.call('resend_verification', {'email': 'owner@example.com'}),
        throwsA(
          isA<SupabaseAccountApiException>()
              .having(
                (error) => error.code,
                'rate limit code',
                'RESEND_RATE_LIMITED',
              )
              .having(
                (error) => error.message,
                'cooldown',
                contains('60 seconds'),
              ),
        ),
      );
    },
  );

  test('structured server failure is service unavailability', () async {
    final api = gateway(
      (_) async => http.Response(
        jsonEncode({
          'error': {'code': 'account_setup_required'},
        }),
        503,
      ),
    );
    await expectLater(
      api.call('refresh', {}),
      throwsA(isA<AccountServiceUnavailableException>()),
    );
  });

  test('connection failures are service unavailability', () async {
    final api = gateway((_) async => throw http.ClientException('DNS failed'));
    await expectLater(
      api.call('refresh', {}),
      throwsA(isA<AccountServiceUnavailableException>()),
    );
  });

  test('timeouts are service unavailability', () async {
    final api = gateway(
      (_) async => throw TimeoutException('Connection timed out'),
    );
    await expectLater(
      api.call('refresh', {}),
      throwsA(isA<AccountServiceUnavailableException>()),
    );
  });

  test(
    'malformed successful response cannot reject remembered credentials',
    () async {
      final api = gateway(
        (_) async => http.Response('<html>proxy</html>', 200),
      );
      await expectLater(
        api.call('refresh', {}),
        throwsA(isA<AccountServiceUnavailableException>()),
      );
    },
  );

  for (final rejection in [
    (status: 401, code: 'invalid_session'),
    (status: 401, code: 'refresh_token_not_found'),
    (status: 403, code: 'account_inactive'),
    (status: 403, code: 'email_not_confirmed'),
    (status: 403, code: 'email_not_verified'),
    (status: 401, code: 'session_expired'),
    (status: 401, code: 'refresh_token_already_used'),
  ]) {
    test('${rejection.code} remains a definite identity rejection', () async {
      final api = gateway(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': rejection.code},
          }),
          rejection.status,
        ),
      );
      await expectLater(
        api.call('refresh', {}),
        throwsA(
          isA<SupabaseAccountApiException>().having(
            (error) => error.invalidSession,
            'invalidSession',
            isTrue,
          ),
        ),
      );
    });
  }

  for (final rejection in [
    (status: 400, code: 'invalid_credentials'),
    (status: 409, code: 'booking_conflict'),
    (status: 429, code: 'rate_limited'),
  ]) {
    test('${rejection.code} remains an application error', () async {
      final api = gateway(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': rejection.code},
          }),
          rejection.status,
        ),
      );
      await expectLater(
        api.call('refresh', {}),
        throwsA(
          isA<SupabaseAccountApiException>().having(
            (error) => error.code,
            'code',
            rejection.code,
          ),
        ),
      );
    });
  }

  test('valid success still returns account response', () async {
    final api = gateway((_) async => http.Response('{"ok":true}', 200));
    expect(await api.call('logout', {}), {'ok': true});
  });
}
