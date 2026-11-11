import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import 'auth_repository.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.app});
  final AppController app;
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _profileForm = GlobalKey<FormState>();
  final _passwordForm = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _email;
  late final TextEditingController _phone;
  final _currentPassword = TextEditingController();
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
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AuthException
              ? error.message
              : 'Unable to save your changes. Please try again.';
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
      await widget.app.auth.changePassword(
        _currentPassword.text,
        _newPassword.text,
      );
      _currentPassword.clear();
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
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _DeleteAccountDialog(remote: _remote),
    );
    if (password == null || !mounted) return;
    await _run(() async {
      await widget.app.deleteAccount(password);
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });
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
    autofillHints: [
      controller == _currentPassword
          ? AutofillHints.password
          : AutofillHints.newPassword,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('My profile')),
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
                Text('Account details', style: theme.textTheme.titleLarge),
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
                        decoration: const InputDecoration(
                          labelText: 'Full name',
                          border: OutlineInputBorder(),
                        ),
                        autofillHints: const [AutofillHints.name],
                        textInputAction: TextInputAction.next,
                        validator: AuthValidation.name,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _email,
                        enabled: !_busy,
                        decoration: const InputDecoration(
                          labelText: 'Email address',
                          border: OutlineInputBorder(),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        autofillHints: const [AutofillHints.email],
                        validator: AuthValidation.email,
                      ),
                      const SizedBox(height: 16),
                      if (widget.app.auth is RemoteContactProfile) ...[
                        TextFormField(
                          controller: _phone,
                          enabled: !_busy,
                          keyboardType: TextInputType.phone,
                          decoration: const InputDecoration(
                            labelText: 'Phone (optional)',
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
                        label: const Text('Save profile'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 16),
                Text('Change password', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                const Text(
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
                          _currentPassword,
                          'Current password',
                          (value) => value == null || value.isEmpty
                              ? 'Enter your current password.'
                              : null,
                        ),
                        const SizedBox(height: 16),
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
                              ? 'Passwords must match.'
                              : null,
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _changePassword,
                          icon: const Icon(Icons.lock_reset),
                          label: const Text('Change password'),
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
                  label: const Text('Sign out'),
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
                  const Text(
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
  final _password = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _understood = false;
  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.remote ? 'Delete account?' : 'Delete local account?'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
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
            TextFormField(
              controller: _password,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Current password',
                border: OutlineInputBorder(),
              ),
              autocorrect: false,
              enableSuggestions: false,
              validator: (value) => value == null || value.isEmpty
                  ? 'Enter your current password.'
                  : null,
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _understood,
              title: const Text('I understand this cannot be undone.'),
              onChanged: (value) => setState(() {
                _understood = value ?? false;
              }),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Keep account'),
      ),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
        onPressed: !_understood
            ? null
            : () {
                if (_form.currentState?.validate() ?? false) {
                  Navigator.pop(context, _password.text);
                }
              },
        child: const Text('Delete account'),
      ),
    ],
  );
}
