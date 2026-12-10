import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import 'auth_screen.dart';

/// Authentication is requested only after opening an account-only feature.
/// Build the feature after login so it captures the authenticated workspace.
class AccountGate extends StatefulWidget {
  const AccountGate({super.key, required this.app, required this.builder});

  final AppController app;
  final WidgetBuilder builder;

  @override
  State<AccountGate> createState() => _AccountGateState();
}

class _AccountGateState extends State<AccountGate> {
  int? _readyOwnerId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app,
    builder: (context, _) {
      final app = widget.app;
      if (app.user == null) {
        _readyOwnerId = null;
        return AuthScreen(app: app);
      }
      if (app.workspaceReady) _readyOwnerId = app.ownerId;
      if (_readyOwnerId != app.ownerId) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      // Keep an initialized feature mounted while its own operation changes the
      // workspace. Disposing it here loses pending futures and their errors.
      // Changing identity still replaces the subtree and its captured owner.
      return Stack(
        children: [
          AbsorbPointer(
            absorbing: !app.workspaceReady,
            child: KeyedSubtree(
              key: ValueKey(app.ownerId),
              child: widget.builder(context),
            ),
          ),
          if (!app.workspaceReady)
            const Positioned.fill(
              child: Scaffold(body: Center(child: CircularProgressIndicator())),
            ),
        ],
      );
    },
  );
}
