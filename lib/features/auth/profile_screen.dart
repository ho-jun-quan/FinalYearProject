import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import '../../l10n/localized_errors.dart';

import '../../app/app_controller.dart';
import 'account_gate.dart';
import 'auth_repository.dart';

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => AccountGate(
    app: app,
    builder: (_) => _ProfileScreenContent(app: app),
  );
}

class _ProfileScreenContent extends StatefulWidget {
  const _ProfileScreenContent({required this.app});
  final AppController app;
  @override
  State<_ProfileScreenContent> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<_ProfileScreenContent> {
  final _profileForm = GlobalKey<FormState>();
  final _passwordForm = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _email;
  late final TextEditingController _phone;
  final _newPassword = TextEditingController();
  final _confirmation = TextEditingController();
  bool _busy = false;
  String? _error;

  bool get _remote => widget.app.auth is RemoteAccountRepository;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.app.user?.name ?? '');
    _email = TextEditingController(text: widget.app.user?.email ?? '');
    _phone = TextEditingController(text: widget.app.user?.phone ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _phone.dispose();
    _newPassword.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function() operation, {
    String failureMessage = 'Unable to save your changes. Please try again.',
  }) async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      final message = error is AuthException ? localizedError(error) : failureMessage;
      // Errors must remain visible while scrolled to Delete account, and after
      // session invalidation closes this route. Capture the app messenger above.
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 8),
          ),
        );
      }
      if (mounted) {
        setState(() {
          _error = message;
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

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveProfile() async {
    if (!(_profileForm.currentState?.validate() ?? false)) return;
    await _run(() async {
      final auth = widget.app.auth;
      if (auth is RemoteContactProfile) {
        await (auth as RemoteContactProfile).updateContactProfile(
          name: _name.text,
          email: _email.text,
          phone: _phone.text,
        );
      } else {
        await auth.updateProfile(name: _name.text, email: _email.text);
      }
      await widget.app.refresh();
      _notice(_remote ? 'Profile updated.' : 'Profile updated on this device.');
    });
  }

  Future<void> _changePassword() async {
    if (!(_passwordForm.currentState?.validate() ?? false)) return;
    await _run(() async {
      await widget.app.auth.changePassword(_newPassword.text);
      _newPassword.clear();
      _confirmation.clear();
      _notice(
        _remote ? 'Password changed.' : 'Password changed. Previous remembered sessions have been revoked.',
      );
    });
  }

  Future<void> _logout() => _run(() async {
    await widget.app.logout();
    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  });

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _DeleteAccountDialog(remote: _remote),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await widget.app.deleteAccount();
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    }, failureMessage: 'Unable to delete your account. Please try again.');
  }

  Widget _passwordInput(
    TextEditingController controller,
    String label,
    String? Function(String?) validator,
  ) => TextFormField(
    controller: controller,
    enabled: !_busy,
    obscureText: true,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
      errorMaxLines: 3,
    ),
    autocorrect: false,
    enableSuggestions: false,
    validator: validator,
    autofillHints: const [AutofillHints.newPassword],
  );

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const LocalizedText('My profile')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_busy) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 16),
                ],
                if (_error != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                LocalizedText('Account details', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  _remote
                      ? 'Your account profile is saved online. An internet connection is required to save changes.'
                      : 'Your account is stored locally on this device. Email changes do not send a verification message.',
                ),
                const SizedBox(height: 20),
                Form(
                  key: _profileForm,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextFormField(
                        controller: _name,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: CarCareLocale.text('Full name'),
                          border: OutlineInputBorder(),
                        ),
                        autofillHints: const [AutofillHints.name],
                        textInputAction: TextInputAction.next,
                        validator: localizedValidator(AuthValidation.name),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _email,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: CarCareLocale.text('Email address'),
                          border: const OutlineInputBorder(),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        autofillHints: const [AutofillHints.email],
                        validator: localizedValidator(AuthValidation.email),
                      ),
                      const SizedBox(height: 16),
                      if (widget.app.auth is RemoteContactProfile) ...[
                        TextFormField(
                          controller: _phone,
                          enabled: !_busy,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: CarCareLocale.text('Phone (optional)'),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) =>
                              value != null && value.length > 40
                              ? 'Enter a phone number of at most 40 characters.'
                              : null,
                        ),
                        const SizedBox(height: 16),
                      ],
                      FilledButton.icon(
                        onPressed: _busy ? null : _saveProfile,
                        icon: const Icon(Icons.save_outlined),
                        label: const LocalizedText('Save profile'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),
                LocalizedText('Change password', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                const LocalizedText(
                  'Choose a different password with uppercase and lowercase letters, a number and a symbol.',
                ),
                const SizedBox(height: 20),
                AutofillGroup(
                  child: Form(
                    key: _passwordForm,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _passwordInput(
                          _newPassword,
                          'New password',
                          AuthValidation.password,
                        ),
                        const SizedBox(height: 16),
                        _passwordInput(
                          _confirmation,
                          'Confirm new password',
                          (value) =>
                              value == null ||
                                  value.isEmpty ||
                                  value != _newPassword.text
                              ? CarCareLocale.text('Passwords must match.')
                              : null,
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _changePassword,
                          icon: const Icon(Icons.lock_reset),
                          label: const LocalizedText('Change password'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _logout,
                  icon: const Icon(Icons.logout),
                  label: const LocalizedText('Sign out'),
                ),
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: _busy ? null : _deleteAccount,
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  icon: const Icon(Icons.delete_forever_outlined),
                  label: Text(
                    _remote ? 'Delete account' : 'Delete local account',
                  ),
                ),
                const SizedBox(height: 16),
                if (!_remote)
                  const LocalizedText(
                    'Email verification and password recovery are unavailable until a real email service is configured.',
                    textAlign: TextAlign.center,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({required this.remote});
  final bool remote;
  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  bool _understood = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.remote ? 'Delete account?' : 'Delete local account?'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.remote
                ? 'This permanently deletes your online account and profile. This account\'s vehicles, service history, diagnostic history, booking drafts and preferences on this device will also be deleted. Other accounts are not affected.'
                : 'This permanently deletes this account and its vehicles, service history, diagnostic history, bookings and preferences from this device. Other accounts are not affected.',
          ),
          const SizedBox(height: 16),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _understood,
            title: const LocalizedText('I understand this cannot be undone.'),
            onChanged: (value) => setState(() {
              _understood = value ?? false;
            }),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const LocalizedText('Keep account'),
      ),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
        onPressed: !_understood ? null : () => Navigator.pop(context, true),
        child: const LocalizedText('Delete account'),
      ),
    ],
  );
}
