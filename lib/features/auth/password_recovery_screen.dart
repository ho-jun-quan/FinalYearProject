import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import '../../l10n/localized_errors.dart';

import 'auth_repository.dart';

/// Email recovery proves access to the account without signing into the app.
class PasswordRecoveryScreen extends StatefulWidget {
  const PasswordRecoveryScreen({
    super.key,
    required this.auth,
    this.initialEmail = '',
  });

  final RemoteAccountRepository auth;
  final String initialEmail;

  @override
  State<PasswordRecoveryScreen> createState() => _PasswordRecoveryScreenState();
}

class _PasswordRecoveryScreenState extends State<PasswordRecoveryScreen> {
  final _emailForm = GlobalKey<FormState>();
  final _resetForm = GlobalKey<FormState>();
  late final TextEditingController _email;
  final _token = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    _email = TextEditingController(text: widget.initialEmail.trim());
  }

  @override
  void dispose() {
    _email.dispose();
    _token.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    if (_busy ||
        (!_codeSent && !(_emailForm.currentState?.validate() ?? false))) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.auth.requestPasswordRecovery(_email.text.trim());
      if (!mounted) return;
      setState(() {
        _codeSent = true;
        _status = 'If an account exists for this email, a recovery code has been sent. Check your inbox and spam folder.';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AuthException
              ? localizedError(error)
              : 'Unable to request a recovery code. Please try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword() async {
    if (_busy || !(_resetForm.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.auth.resetPasswordWithCode(
        email: _email.text.trim(),
        token: _token.text.trim(),
        newPassword: _password.text,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AuthException
              ? error.message
              : 'Unable to reset your password. Please try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _changeEmail() {
    setState(() {
      _codeSent = false;
      _error = null;
      _status = null;
      _token.clear();
      _password.clear();
      _confirmation.clear();
    });
  }

  Widget _notice(String message, {bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        margin: const EdgeInsets.only(bottom: 20),
        decoration: BoxDecoration(
          color: error ? colors.errorContainer : colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: LocalizedText(
          message,
          style: TextStyle(
            color: error ? colors.onErrorContainer : colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const LocalizedText('Reset password')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.lock_reset, size: 56),
                    const SizedBox(height: 16),
                    Text(
                      _codeSent
                          ? 'Choose a new password'
                          : 'Recover your account',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _codeSent
                          ? 'Enter the recovery code sent to ${_email.text.trim()}.'
                          : 'Enter your account email to request a recovery code. An internet connection is required.',
                    ),
                    const SizedBox(height: 24),
                    if (_error != null) _notice(_error!, error: true),
                    if (_status != null) _notice(_status!),
                    if (_busy) ...[
                      const LinearProgressIndicator(),
                      const SizedBox(height: 20),
                    ],
                    if (!_codeSent)
                      Form(
                        key: _emailForm,
                        child: TextFormField(
                          key: const ValueKey('recovery-email'),
                          controller: _email,
                          enabled: !_busy,
                          decoration: InputDecoration(
                            labelText: CarCareLocale.text('Email address'),
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.email_outlined),
                          ),
                          keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.email],
                          autocorrect: false,
                          textInputAction: TextInputAction.done,
                          validator: localizedValidator(AuthValidation.email),
                          onFieldSubmitted: (_) => _sendCode(),
                        ),
                      )
                    else
                      Form(
                        key: _resetForm,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextFormField(
                              key: const ValueKey('recovery-code'),
                              controller: _token,
                              enabled: !_busy,
                              decoration: InputDecoration(
                                labelText: CarCareLocale.text('Recovery code'),
                                border: OutlineInputBorder(),
                              ),
                              keyboardType: TextInputType.number,
                              autofillHints: const [AutofillHints.oneTimeCode],
                              autocorrect: false,
                              textInputAction: TextInputAction.next,
                              validator: (value) =>
                                  value == null || value.trim().isEmpty
                                  ? 'Enter the recovery code from your email.'
                                  : null,
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              key: const ValueKey('recovery-password'),
                              controller: _password,
                              enabled: !_busy,
                              obscureText: _obscure,
                              decoration: InputDecoration(
                                labelText: CarCareLocale.text('New password'),
                                border: const OutlineInputBorder(),
                                errorMaxLines: 3,
                                suffixIcon: IconButton(
                                  tooltip: _obscure
                                      ? 'Show password'
                                      : 'Hide password',
                                  onPressed: _busy
                                      ? null
                                      : () => setState(
                                          () => _obscure = !_obscure,
                                        ),
                                  icon: Icon(
                                    _obscure
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                              ),
                              autofillHints: const [AutofillHints.newPassword],
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.next,
                              validator: localizedValidator(AuthValidation.password),
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              key: const ValueKey('recovery-confirm'),
                              controller: _confirmation,
                              enabled: !_busy,
                              obscureText: _obscure,
                              decoration: InputDecoration(
                                labelText: CarCareLocale.text('Confirm new password'),
                                border: OutlineInputBorder(),
                              ),
                              autofillHints: const [AutofillHints.newPassword],
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.done,
                              onFieldSubmitted: (_) => _resetPassword(),
                              validator: (value) =>
                                  value == null ||
                                      value.isEmpty ||
                                      value != _password.text
                                  ? CarCareLocale.text('Passwords must match.')
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : _codeSent
                          ? _resetPassword
                          : _sendCode,
                      child: Text(
                        _codeSent ? 'Reset password' : 'Send recovery code',
                      ),
                    ),
                    if (_codeSent) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _busy ? null : _sendCode,
                        child: const LocalizedText('Send another code'),
                      ),
                      TextButton(
                        onPressed: _busy ? null : _changeEmail,
                        child: const LocalizedText('Use a different email'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
