import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/supabase_account_api.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/bookings/workshop_picker_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingPortal implements PortalBookingRepository {
  Object failure = const AccountServiceUnavailableException(
    'The workshop service needs configuration. Contact the administrator.',
  );
  int requests = 0;

  @override
  Future<List<Workshop>> workshops(
    int ownerId, {
    double? latitude,
    double? longitude,
    double? radiusKm,
  }) async {
    requests++;
    throw failure;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('shows configuration failure and retries with the current error', (
    tester,
  ) async {
    final portal = _FailingPortal();
    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopPickerScreen(
          portal: portal,
          ownerId: 1,
          latitude: 3,
          longitude: 101,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'The workshop service needs configuration. Contact the administrator.',
      ),
      findsOneWidget,
    );
    portal.failure = const AuthException(
      'Your account session has ended. Please sign in again.',
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(portal.requests, 2);
    expect(
      find.text('Your account session has ended. Please sign in again.'),
      findsOneWidget,
    );
  });

  testWidgets('unknown errors are hidden behind the safe fallback', (
    tester,
  ) async {
    final portal = _FailingPortal()
      ..failure = StateError('private database details');
    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopPickerScreen(
          portal: portal,
          ownerId: 1,
          latitude: 3,
          longitude: 101,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Could not load registered workshops. Check your connection and try again.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('private database'), findsNothing);
  });
}
