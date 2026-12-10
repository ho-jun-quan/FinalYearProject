import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'auth_repository.dart';

/// Only public application configuration belongs in a Flutter build.
class SupabaseAccountConfig {
  SupabaseAccountConfig({
    required String url,
    required String publishableKey,
    bool allowLocalHttp = const bool.fromEnvironment(
      'SUPABASE_ALLOW_LOCAL_HTTP',
    ),
  }) : url = _url(url, allowLocalHttp: allowLocalHttp),
       publishableKey = _clientKey(publishableKey);

  factory SupabaseAccountConfig.fromEnvironment() => SupabaseAccountConfig(
    url: const String.fromEnvironment('SUPABASE_URL'),
    publishableKey: const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
  );

  final Uri url;
  final String publishableKey;
  String get issuer => url.origin;
  Uri get accountEndpoint => url.resolve('/functions/v1/client-account');

  static Uri _url(String value, {required bool allowLocalHttp}) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !(uri.scheme == 'https' ||
            kDebugMode &&
                allowLocalHttp &&
                uri.scheme == 'http' &&
                _isLocalHost(uri.host)) ||
        uri.host.isEmpty ||
        // Uri removes empty userinfo, so also inspect the original input.
        (uri.userInfo.isNotEmpty || value.contains('@')) ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const AuthException(
        'Set SUPABASE_URL to your HTTPS Supabase project URL. Local HTTP requires a debug build, SUPABASE_ALLOW_LOCAL_HTTP=true, and a loopback or private network IP address.',
      );
    }
    return Uri.parse(uri.origin);
  }

  static bool _isLocalHost(String host) {
    if (host == 'localhost' || host == '::1' || host == '[::1]') return true;
    // Only canonical literal IPv4 addresses are accepted. DNS names, shortened
    // addresses and octal-looking forms could resolve outside the local network.
    final parts = host.split('.');
    if (parts.length != 4 ||
        parts.any((part) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(part))) {
      return false;
    }
    final octets = parts.map(int.parse).toList();
    if (octets.any((octet) => octet > 255)) return false;
    return octets[0] == 127 ||
        octets[0] == 10 ||
        octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31 ||
        octets[0] == 192 && octets[1] == 168;
  }

  static String _clientKey(String value) {
    final key = value.trim();
    if (key.startsWith('sb_publishable_') && key.length > 20) return key;
    // Accept a legacy anon JWT only after inspecting its public role claim.
    final parts = key.split('.');
    if (parts.length == 3) {
      try {
        final claims = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
        );
        if (claims is Map && claims['role'] == 'anon') return key;
      } on FormatException {
        // Fall through to the same safe configuration message.
      }
    }
    throw const AuthException(
      'Set SUPABASE_PUBLISHABLE_KEY to a publishable or legacy anon key. Server secret and service-role keys cannot be used in the mobile app.',
    );
  }
}

/// The service could not answer; this does not reject an existing identity.
class AccountServiceUnavailableException extends AuthException {
  const AccountServiceUnavailableException(super.message);
}

class SupabaseAccountApiException extends AuthException {
  const SupabaseAccountApiException(
    super.message, {
    required this.code,
    required this.status,
    super.lockedUntil,
  });
  final String code;
  final int status;
  @override
  bool get requiresEmailVerification => const {
    'EMAIL_NOT_VERIFIED',
    'email_not_verified',
    'email_not_confirmed',
  }.contains(code);
  bool get invalidSession =>
      (requiresEmailVerification ||
      code == 'account_inactive' ||
      status == 401 &&
          const {
            'invalid_session',
            'session_expired',
            'refresh_token_not_found',
            'refresh_token_already_used',
            'user_not_found',
          }.contains(code));
}

abstract interface class SupabaseAccountApi {
  String get issuer;
  Future<Map<String, Object?>> call(
    String action,
    Map<String, Object?> values, {
    String? accessToken,
  });
  void close();
}

abstract interface class SupabaseFunctionApi {
  Future<Map<String, Object?>> callFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required String accessToken,
  });
}

/// Auth and administrator operations execute in the deployed Edge Function.
/// Neither responses nor exceptions include request credentials or raw bodies.
class HttpSupabaseAccountApi
    implements SupabaseAccountApi, SupabaseFunctionApi {
  HttpSupabaseAccountApi(this.config, {http.Client? client})
    : _client = client ?? http.Client();
  final SupabaseAccountConfig config;
  final http.Client _client;
  @override
  String get issuer => config.issuer;

  @override
  Future<Map<String, Object?>> call(
    String action,
    Map<String, Object?> values, {
    String? accessToken,
  }) => _request(
    config.accountEndpoint,
    action,
    values,
    accessToken: accessToken,
  );

  @override
  Future<Map<String, Object?>> callFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required String accessToken,
  }) {
    if (!const {'client-bookings', 'client-data'}.contains(functionName)) {
      throw ArgumentError('Unsupported server function.');
    }
    return _request(
      config.url.resolve('/functions/v1/$functionName'),
      action,
      values,
      accessToken: accessToken,
    );
  }

  Future<Map<String, Object?>> _request(
    Uri endpoint,
    String action,
    Map<String, Object?> values, {
    String? accessToken,
  }) async {
    try {
      final request = http.Request('POST', endpoint)
        ..followRedirects = false
        ..headers.addAll({
          'apikey': config.publishableKey,
          'Content-Type': 'application/json',
          if (accessToken != null) 'Authorization': 'Bearer $accessToken',
        })
        ..body = jsonEncode({...values, 'action': action});
      // Do not forward caller credentials to a redirected host. The timeout
      // covers connection and response consumption together.
      final response = await (() async {
        final streamed = await _client.send(request);
        return http.Response.fromStream(streamed);
      })().timeout(const Duration(seconds: 20));
      Map<String, Object?>? data;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) data = decoded;
      } on FormatException {
        // Gateway/proxy HTML must never be displayed as an authentication error.
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        if (data == null) {
          throw const AccountServiceUnavailableException(
            'The account service returned an invalid response. Please try again.',
          );
        }
        return data;
      }
      final error = data?['error'];
      final fields = error is Map ? error : const <String, Object?>{};
      final code = fields['code'] is String
          ? fields['code'] as String
          : response.statusCode == 401
          ? 'invalid_session'
          : 'account_service_error';
      // Only known codes are translated; do not trust arbitrary upstream text.
      final message = switch (code) {
        'EMAIL_NOT_VERIFIED' || 'email_not_verified' || 'email_not_confirmed' =>
          'Activate your account using the link in your email, then sign in.',
        'RESEND_RATE_LIMITED' => 'Wait at least 60 seconds before resending. If you have made several requests, try again later.',
        'EMAIL_DELIVERY_FAILED' =>
          'The verification email could not be sent. Please try again later.',
        'VERIFICATION_UNAVAILABLE' =>
          'Email verification is unavailable. Please try again later.',
        'account_inactive' =>
          'Your account is inactive. Contact the administrator.',
        'legacy_account_link_required' => 'An administrator must link this existing portal account before it can be used.',
        'slot_unavailable' =>
          'That appointment slot is no longer available. Choose another slot.',
        'diagnostics_expired' =>
          'The attached readings have expired. Submit again to refresh them.',
        'workshop_unavailable' => 'This workshop is not accepting requests.',
        'workshop_schedule_invalid' => 'This workshop has not configured valid opening hours. Choose another workshop.',
        'booking_conflict' || 'idempotency_conflict' =>
          'This request changed. Refresh its status before trying again.',
        'booking_not_found' =>
          'This appointment was not found in your account.',
        'data_conflict' =>
          'This record changed in Supabase. Review it in Cloud sync.',
        'vehicle_ownership_conflict' => 'This registration belongs to another vehicle record. Review it in Cloud sync.',
        'vehicle_not_found' =>
          'Sync the vehicle before its maintenance or diagnostic records.',
        'invalid_data' =>
          'Check this vehicle or maintenance record before retrying sync.',
        'invalid_booking' ||
        'invalid_input' => 'Check the request details and try again.',
        'location_required' || 'location_stale' => 'Enable location access and capture a fresh GPS location before sending this emergency request.',
        'no_nearby_workshops' =>
          'No participating workshops were found within the selected distance.',
        'schema_setup_required' => 'The workshop service needs configuration. Contact the administrator.',
        'invalid_credentials' => 'Invalid email or password.',
        'account_locked' =>
          'Too many failed attempts. Try again after 15 minutes.',
        'email_exists' => 'An account with this email already exists.',
        'invalid_password' =>
          'Use 8–128 characters with upper/lowercase, a number and a symbol.',
        'invalid_recovery_code' =>
          'The recovery code is invalid or has expired. Request a new code.',
        'current_password_invalid' => 'The current password is incorrect.',
        'same_password' => 'Choose a different new password.',
        'account_setup_required' => 'The account service needs configuration. Contact the app administrator.',
        'rate_limited' => 'Too many requests. Please wait before trying again.',
        'invalid_session' ||
        'session_expired' ||
        'user_not_found' ||
        'refresh_token_not_found' ||
        'refresh_token_already_used' =>
          'Your account session has ended. Please sign in again.',
        _ => 'The account service is unavailable. Please try again.',
      };
      final failure = SupabaseAccountApiException(
        message,
        code: code,
        status: response.statusCode,
        lockedUntil: fields['locked_until'] is String
            ? DateTime.tryParse(fields['locked_until'] as String)
            : null,
      );
      if (!failure.invalidSession &&
          (failure.status >= 500 ||
              response.statusCode >= 300 && response.statusCode < 400 ||
              response.statusCode == 408)) {
        throw AccountServiceUnavailableException(message);
      }
      throw failure;
    } on TimeoutException {
      throw const AccountServiceUnavailableException(
        'The account service timed out. Check your connection and try again.',
      );
    } on http.ClientException {
      throw const AccountServiceUnavailableException(
        'Unable to reach the account service. Check your internet connection and try again.',
      );
    }
  }

  @override
  void close() => _client.close();
}
