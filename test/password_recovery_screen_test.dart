import 'dart:async';

import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/password_recovery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecoveryAuth implements RemoteAccountRepository {
  @override
  bool get isRemote => true;
  final requests = <String>[];
  final resets = <({String email, String token, String password})>[];
  Object? requestError;
  Object? resetError;
  Completer<void>? requestGate;
  Completer<void>? resetGate;

  @override
  Future<void> requestPasswordRecovery(String email) async {
    requests.add(email);
    await requestGate?.future;
    if (requestError case final error?) throw error;
  }

  @override
  Future<void> resetPasswordWithCode({
    required String email,
    required String token,
    required String newPassword,
  }) async {
    resets.add((email: email, token: token, password: newPassword));
    await resetGate?.future;
    if (resetError case final error?) throw error;
  }
}

Finder _field(String key) => find.byKey(ValueKey(key));
Finder _button(String label) => find.widgetWithText(FilledButton, label);

Future<void> _open(
  WidgetTester tester,
  _RecoveryAuth auth, {
  String email = 'owner@example.com',
  void Function(bool?)? onComplete,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) =>
                      PasswordRecoveryScreen(auth: auth, initialEmail: email),
                ),
              );
              onComplete?.call(result);
            },
            child: const Text('Recover account'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Recover account'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _fillReset(
  WidgetTester tester, {
  String password = 'Carcare!2026',
  String confirmation = 'Carcare!2026',
}) async {
  await tester.enterText(_field('recovery-code'), ' 123456 ');
  await tester.enterText(_field('recovery-password'), password);
  await tester.enterText(_field('recovery-confirm'), confirmation);
}

void main() {
  testWidgets(
    'recovery completes with an email code and prevents duplicate requests',
    (tester) async {
      final auth = _RecoveryAuth()..requestGate = Completer<void>();
      bool? completed;
      await _open(
        tester,
        auth,
        email: ' owner@example.com ',
        onComplete: (value) => completed = value,
      );
      final send = _button('Send recovery code');
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pump();
      expect(auth.requests, ['owner@example.com']);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      expect(
        tester.widget<TextFormField>(_field('recovery-email')).enabled,
        isFalse,
      );
      auth.requestGate!.complete();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('If an account exists for this email'),
        findsOneWidget,
      );
      await _fillReset(tester);
      auth.resetGate = Completer<void>();
      final reset = _button('Reset password');
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pump();
      expect(tester.widget<FilledButton>(reset).onPressed, isNull);
      expect(auth.resets, [
        (email: 'owner@example.com', token: '123456', password: 'Carcare!2026'),
      ]);
      expect(completed, isNull);
      auth.resetGate!.complete();
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      expect(find.byType(PasswordRecoveryScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'invalid email, password complexity and mismatch block recovery writes',
    (tester) async {
      final auth = _RecoveryAuth();
      await _open(tester, auth, email: 'invalid');
      await _tap(tester, _button('Send recovery code'));
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(auth.requests, isEmpty);
      await tester.enterText(_field('recovery-email'), 'owner@example.com');
      await _tap(tester, _button('Send recovery code'));
      await _fillReset(tester, password: 'weak', confirmation: 'weak');
      await _tap(tester, _button('Reset password'));
      expect(find.textContaining('Use 8'), findsOneWidget);
      expect(auth.resets, isEmpty);
      await _fillReset(tester, confirmation: 'Different!2026');
      await _tap(tester, _button('Reset password'));
      expect(find.text('Passwords must match.'), findsOneWidget);
      expect(auth.resets, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'delivery and expired-code errors allow retry, resend and another email',
    (tester) async {
      final auth = _RecoveryAuth()
        ..requestError = const AuthException('Check your internet connection.');
      await _open(tester, auth);
      await _tap(tester, _button('Send recovery code'));
      expect(find.text('Check your internet connection.'), findsOneWidget);
      expect(_field('recovery-email'), findsOneWidget);
      auth.requestError = null;
      await _tap(tester, _button('Send recovery code'));
      await _fillReset(tester);
      auth.resetError = const AuthException(
        'The recovery code is invalid or expired.',
      );
      await _tap(tester, _button('Reset password'));
      expect(
        find.text('The recovery code is invalid or expired.'),
        findsOneWidget,
      );
      expect(_field('recovery-code'), findsOneWidget);
      await _tap(tester, find.widgetWithText(TextButton, 'Send another code'));
      expect(auth.requests, hasLength(3));
      expect(
        find.textContaining('If an account exists for this email'),
        findsOneWidget,
      );
      await _tap(
        tester,
        find.widgetWithText(TextButton, 'Use a different email'),
      );
      expect(_field('recovery-email'), findsOneWidget);
      expect(_field('recovery-code'), findsNothing);
      await tester.enterText(_field('recovery-email'), 'other@example.com');
      await _tap(tester, _button('Send recovery code'));
      expect(auth.requests.last, 'other@example.com');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recovery remains scrollable on a small screen with enlarged text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final auth = _RecoveryAuth();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: PasswordRecoveryScreen(
            auth: auth,
            initialEmail: 'owner@example.com',
          ),
        ),
      );
      await _tap(tester, _button('Send recovery code'));
      await _fillReset(tester, confirmation: 'Different!2026');
      await _tap(tester, _button('Reset password'));
      expect(find.text('Passwords must match.'), findsOneWidget);
      await tester.ensureVisible(find.text('Use a different email'));
      expect(tester.takeException(), isNull);
    },
  );
}
