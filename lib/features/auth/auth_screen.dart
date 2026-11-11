import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import 'auth_repository.dart';
import 'password_recovery_screen.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, required this.app});
  final AppController app;
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _registration = false;
  bool _remember = false;
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  String? _status;

  bool get _remote => widget.app.auth is RemoteAccountRepository;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !(_form.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      if (_registration) {
        await widget.app.auth.register(
          name: _name.text,
          email: _email.text,
          password: _password.text,
        );
        if (!mounted) return;
        setState(() {
          _registration = false;
          _password.clear();
          _confirm.clear();
          _status = _remote ? 'Account created. Sign in to continue.' : 'Account created on this device. Sign in to continue. No verification email was sent.';
        });
      } else {
        await widget.app.auth.login(
          _email.text,
          _password.text,
          rememberMe: _remember,
        );
        await widget.app.signedIn();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AuthException
              ? error.message
              : 'Unable to complete sign-in. Please try again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  void _toggleRegistration() {
    setState(() {
      _registration = !_registration;
      _error = null;
      _status = null;
      _password.clear();
      _confirm.clear();
    });
    _form.currentState?.reset();
  }

  Future<void> _recoverPassword() async {
    final auth = widget.app.auth;
    if (auth is! RemoteAccountRepository) {
      await _recoveryInformation();
      return;
    }
    final reset = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => PasswordRecoveryScreen(
          auth: auth as RemoteAccountRepository,
          initialEmail: _email.text,
        ),
      ),
    );
    if (reset == true && mounted) {
      setState(() {
        _password.clear();
        _error = null;
        _status = 'Password reset. Sign in with your new password.';
      });
    }
  }

  Future<void> _recoveryInformation() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Password recovery unavailable'),
      content: const Text(
        'This app uses accounts stored on this device. Email verification and password recovery are unavailable until a real email service is connected. No recovery email can be sent. If you know your password, change it from your profile.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Understood'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: AutofillGroup(
                child: Form(
                  key: _form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      CircleAvatar(
                        radius: 36,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          Icons.car_repair,
                          size: 42,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'CarCare',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _registration
                            ? _remote
                                  ? 'Create your account'
                                  : 'Create your local account'
                            : 'Welcome back',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 28),
                      if (_status != null) ...[
                        _AuthNotice(message: _status!, error: false),
                        const SizedBox(height: 16),
                      ],
                      if (_error != null) ...[
                        _AuthNotice(message: _error!, error: true),
                        const SizedBox(height: 16),
                      ],
                      if (_registration) ...[
                        TextFormField(
                          controller: _name,
                          enabled: !_busy,
                          decoration: const InputDecoration(
                            labelText: 'Full name',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.person_outline),
                          ),
                          validator: AuthValidation.name,
                          autofillHints: const [AutofillHints.name],
                          textInputAction: TextInputAction.next,
                        ),
                        const SizedBox(height: 16),
                      ],
                      TextFormField(
                        controller: _email,
                        enabled: !_busy,
                        decoration: const InputDecoration(
                          labelText: 'Email address',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.email_outlined),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        autofillHints: const [AutofillHints.email],
                        textInputAction: TextInputAction.next,
                        validator: AuthValidation.email,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _password,
                        enabled: !_busy,
                        obscureText: _obscure,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          border: const OutlineInputBorder(),
                          prefixIcon: const Icon(Icons.lock_outline),
                          errorMaxLines: 3,
                          suffixIcon: IconButton(
                            tooltip: _obscure
                                ? 'Show password'
                                : 'Hide password',
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _obscure = !_obscure;
                                  }),
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        autofillHints: [
                          _registration
                              ? AutofillHints.newPassword
                              : AutofillHints.password,
                        ],
                        textInputAction: _registration
                            ? TextInputAction.next
                            : TextInputAction.done,
                        onFieldSubmitted: (_) {
                          if (!_registration) _submit();
                        },
                        validator: _registration
                            ? AuthValidation.password
                            : (value) => value == null || value.isEmpty
                                  ? 'Enter your password.'
                                  : null,
                      ),
                      if (_registration) ...[
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _confirm,
                          enabled: !_busy,
                          obscureText: _obscure,
                          decoration: const InputDecoration(
                            labelText: 'Confirm password',
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.lock_outline),
                          ),
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _submit(),
                          validator: (value) =>
                              value != _password.text ||
                                  value == null ||
                                  value.isEmpty
                              ? 'Passwords must match.'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Use at least 8 characters, including uppercase and lowercase letters, a number and a symbol.',
                        ),
                      ] else ...[
                        CheckboxListTile(
                          value: _remember,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: const Text('Remember me'),
                          subtitle: const Text(
                            'Keep me signed in on this device for up to 30 days.',
                          ),
                          onChanged: _busy
                              ? null
                              : (value) => setState(() {
                                  _remember = value ?? false;
                                }),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _busy ? null : _recoverPassword,
                            child: const Text('Forgot password?'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: _busy
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  _registration ? 'Create account' : 'Sign in',
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: _busy ? null : _toggleRegistration,
                        child: Text(
                          _registration
                              ? 'Already registered? Sign in'
                              : 'New to CarCare? Create an account',
                        ),
                      ),
                      const SizedBox(height: 20),
                      _AuthNotice(
                        message: _remote
                            ? 'Account sign-in and recovery require an internet connection. Select Remember me when signing in to reopen your saved account offline for up to 30 days if the internet or account service is unavailable. Vehicle records and booking drafts remain available on this device; sending bookings requires a connection.'
                            : 'Local accounts work online and offline. Email verification and recovery are not available. Your local bookings are not automatically sent to workshops.',
                        error: false,
                      ),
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
}

class _AuthNotice extends StatelessWidget {
  const _AuthNotice({required this.message, required this.error});
  final String message;
  final bool error;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: error ? colors.errorContainer : colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          message,
          style: TextStyle(
            color: error ? colors.onErrorContainer : colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
