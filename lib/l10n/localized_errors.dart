import '../features/auth/supabase_account_api.dart';
import 'locale_controller.dart';

String localizedError(Object error) {
  final l = CarCareLocale.messages;
  if (error is SupabaseAccountApiException) {
    return switch (error.code.toLowerCase()) {
      'invalid_credentials' ||
      'invalid_login_credentials' => l.invalidCredentials,
      'email_not_verified' || 'email_not_confirmed' => l.emailUnverified,
      'invalid_session' || 'session_expired' => l.sessionExpired,
      'rate_limited' ||
      'too_many_requests' ||
      'account_locked' => l.rateLimited,
      _ => CarCareLocale.text(error.message),
    };
  }
  final message = error.toString().replaceFirst(
    RegExp(r'^(Invalid argument\(s\): |Bad state: |Exception: )'),
    '',
  );
  return CarCareLocale.text(message);
}

String? Function(String?) localizedValidator(
  String? Function(String?) validator,
) => (value) {
  final message = validator(value);
  return message == null ? null : CarCareLocale.text(message);
};
