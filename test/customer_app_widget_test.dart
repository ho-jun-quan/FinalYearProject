import 'dart:async';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/app/carcare_app.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/auth_screen.dart';
import 'package:carcare_mobileapp/features/bookings/booking_screens.dart';
import 'package:carcare_mobileapp/features/bookings/bookings.dart';
import 'package:carcare_mobileapp/features/auth/profile_screen.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/customer/customer_shell.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
import 'package:carcare_mobileapp/features/settings/cloud_sync_screen.dart';
import 'package:carcare_mobileapp/features/health/health_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/memory_record_store.dart';
import 'mock_scanner.dart';

class _TestAuth implements AuthRepository {
  _TestAuth({this.currentUser});
  @override
  Account? currentUser;
  int registrations = 0;
  int logins = 0;
  bool? remembered;
  String? changedPassword;
  int deletions = 0;
  @override
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  }) async {
    registrations++;
    return Account(id: 1, name: name, email: email);
  }

  @override
  Future<Account> login(
    String email,
    String password, {
    required bool rememberMe,
  }) async {
    logins++;
    remembered = rememberMe;
    return currentUser = Account(id: 1, name: 'Pixel Owner', email: email);
  }

  @override
  Future<Account?> restoreSession() async => currentUser;
  @override
  Future<void> logout() async {
    currentUser = null;
  }

  @override
  Future<Account> updateProfile({
    required String name,
    required String email,
  }) async =>
      currentUser = Account(id: currentUser!.id, name: name, email: email);
  @override
  Future<void> changePassword(String newPassword) async {
    changedPassword = newPassword;
  }

  @override
  Future<void> deleteAccount() async {
    deletions++;
    currentUser = null;
  }
}

class _TestRemoteAuth extends _TestAuth implements RemoteAccountRepository {
  @override
  bool get isRemote => true;
  @override
  Future<void> requestPasswordRecovery(String email) async {}
  @override
  Future<void> resetPasswordWithCode({
    required String email,
    required String token,
    required String newPassword,
  }) async {}
}

class _SessionAwareRemoteAuth extends _TestRemoteAuth
    implements AccountSessionLifecycle {
  final _events = StreamController<void>.broadcast();
  Future<void>? _settled;
  @override
  Stream<void> get onSessionInvalidated => _events.stream;
  @override
  Future<void> get settledFuture => _settled ?? Future<void>.value();
  void expire() {
    currentUser = null;
    _events.add(null);
  }

  @override
  void dispose() {
    _settled ??= _events.close();
  }
}

class _ProfileVerificationAuth extends _SessionAwareRemoteAuth {
  @override
  Future<Account> updateProfile({
    required String name,
    required String email,
  }) async {
    expire();
    throw const EmailVerificationRequiredException();
  }
}

class _DelayedDeletionAuth extends _SessionAwareRemoteAuth {
  final started = Completer<void>();
  Completer<void> deletion = Completer<void>();
  bool endSessionOnFailure = false;

  @override
  Future<void> deleteAccount() async {
    deletions++;
    if (!started.isCompleted) started.complete();
    try {
      await deletion.future;
    } catch (_) {
      if (endSessionOnFailure) expire();
      rethrow;
    }
    currentUser = null;
  }
}

class _SignedInSignupAuth extends _TestRemoteAuth {
  @override
  Future<Account> register({
    required String name,
    required String email,
    required String password,
  }) async {
    registrations++;
    return currentUser = Account(
      id: 1,
      name: name,
      email: email.trim().toLowerCase(),
    );
  }
}

final List<AppController> _activeControllers = [];

AppController _controller(_TestAuth auth) {
  final store = MemoryRecordStore();
  final monitor = DiagnosticsMonitor(
    telemetry: TelemetryRepository(store),
    onAlert: (title, body, {bool severe = false}) async {},
    transport: MockScanner({}),
    backgroundWorker: true,
    cancelAlarm: () async {},
  );
  final app = AppController(
    // Native connectivity, permissions, and notification delivery are excluded
    // through explicit dependency injection; real feature state still runs.
    database: LocalDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
    store: store,
    auth: auth,
    internet: InternetMonitor(),
    deviceNotifications: NotificationGateway(),
    monitor: monitor,
  );
  _activeControllers.add(app);
  return app;
}

void _widgetTest(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      // Flutter checks fake-async timers before package:test tearDown callbacks.
      // Dispose inside the widget test and flush asynchronous scanner shutdown.
      await tester.pumpWidget(const SizedBox.shrink());
      for (final app in _activeControllers) {
        app.dispose();
      }
      _activeControllers.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
    }
  });
}

void _viewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

const _account = Account(
  id: 1,
  name: 'Pixel Owner',
  email: 'pixel@example.com',
);
const _vehicle = Vehicle(
  id: 'pixel-car',
  ownerId: 1,
  plate: 'WXY1234',
  make: 'Proton',
  model: 'Saga',
  year: 2020,
  mileage: 55000,
);
const _secondVehicle = Vehicle(
  id: 'other-car',
  ownerId: 1,
  plate: 'ABC5678',
  make: 'Perodua',
  model: 'Myvi',
  year: 2022,
  mileage: 18000,
);

Future<void> _submitCloudSignup(
  WidgetTester tester,
  _SignedInSignupAuth auth,
) async {
  _viewport(tester, const Size(412, 915));
  await tester.pumpWidget(CarCareApp(controller: _controller(auth)));
  await tester.tap(find.byTooltip('Account profile'));
  await tester.pumpAndSettle();
  final createLink = find.text('New to CarCare? Create an account');
  await tester.ensureVisible(createLink);
  await tester.tap(createLink);
  await tester.pumpAndSettle();
  final fields = find.byType(TextFormField);
  for (final entry in [
    (0, 'Pixel Owner'),
    (1, ' PIXEL@EXAMPLE.COM '),
    (2, 'Carcare!2026'),
    (3, 'Carcare!2026'),
  ]) {
    await tester.enterText(fields.at(entry.$1), entry.$2);
  }
  final create = find.widgetWithText(FilledButton, 'Create account');
  await tester.ensureVisible(create);
  await tester.tap(create);
  await tester.pumpAndSettle();
}

void main() {
  sqfliteFfiInit();

  for (final existingRequest in [false, true]) {
    _widgetTest(
      'critical fault alert opens the emergency form with ${existingRequest ? 'an active' : 'no active'} request',
      (tester) async {
        _viewport(tester, const Size(412, 915));
        final app = _controller(_TestAuth(currentUser: _account));
        await app.vehicles.save(_account.id, _vehicle);
        await app.store.put(
          _account.id,
          'dtcAlertState',
          _vehicle.id,
          {'presented': {'P0217': 1}},
          vehicleId: _vehicle.id,
        );
        if (existingRequest) {
          final time = DateTime.utc(2026);
          final booking = Booking(
            id: 'existing-request',
            workshopName: 'Emergency Workshop',
            customerSnapshot: const {},
            vehicleSnapshot: _vehicle.toJson(),
            vehicleId: _vehicle.id,
            scheduledAt: time,
            createdAt: time,
            updatedAt: time,
            status: BookingStatus.pending,
            emergency: true,
          );
          await app.store.put(
            _account.id,
            'booking',
            booking.id,
            booking.toJson(),
            vehicleId: _vehicle.id,
          );
        }
        await app.refresh();
        expect(app.diagnostics.severeFault, isTrue);

        await tester.pumpWidget(CarCareApp(controller: app));
        await tester.pumpAndSettle();
        final action = find.widgetWithText(
          FilledButton,
          'Request emergency assistance',
        );
        final dialog = find.byType(AlertDialog);
        expect(
          find.descendant(of: find.byType(MaterialBanner), matching: action),
          findsOneWidget,
        );
        await tester.tap(find.descendant(of: dialog, matching: action));
        await tester.pumpAndSettle();

        expect(dialog, findsNothing);
        expect(app.diagnostics.severeFault, isFalse);
        final form = tester.widget<BookingFormScreen>(
          find.byType(BookingFormScreen),
        );
        expect(form.emergency, isTrue);
        expect(form.triggeredByFault, isTrue);
        expect(find.text('Emergency request draft'), findsOneWidget);
        expect(find.byType(BookingListScreen), findsNothing);
        expect(
          await app.bookings.list(_account.id),
          hasLength(existingRequest ? 1 : 0),
        );
      },
    );
  }

  _widgetTest('profile changes password with only a matching new password', (
    tester,
  ) async {
    _viewport(tester, const Size(412, 915));
    final auth = _TestAuth(currentUser: _account);
    await tester.pumpWidget(CarCareApp(controller: _controller(auth)));
    await tester.tap(find.byTooltip('Account profile'));
    await tester.pumpAndSettle();
    expect(find.text('Current password'), findsNothing);
    final newPassword = find.widgetWithText(TextFormField, 'New password');
    final confirmation = find.widgetWithText(
      TextFormField,
      'Confirm new password',
    );
    expect(find.byType(TextFormField), findsNWidgets(4));
    await tester.enterText(newPassword, 'Changed!2026');
    await tester.enterText(confirmation, 'Different!2026');
    final change = find.widgetWithText(OutlinedButton, 'Change password');
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(auth.changedPassword, isNull);
    expect(find.text('Passwords must match.'), findsOneWidget);
    await tester.enterText(confirmation, 'Changed!2026');
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(auth.changedPassword, 'Changed!2026');
    expect(find.textContaining('Password changed.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final remote in [false, true]) {
    _widgetTest(
      '${remote ? 'online' : 'local'} deletion requires confirmation without a password',
      (tester) async {
        _viewport(tester, const Size(412, 915));
        final auth = remote
            ? (_TestRemoteAuth()..currentUser = _account)
            : _TestAuth(currentUser: _account);
        await tester.pumpWidget(CarCareApp(controller: _controller(auth)));
        await tester.tap(find.byTooltip('Account profile'));
        await tester.pumpAndSettle();
        final open = find.widgetWithText(
          TextButton,
          remote ? 'Delete account' : 'Delete local account',
        );
        await tester.scrollUntilVisible(
          open,
          250,
          scrollable: find
              .descendant(
                of: find.byType(ProfileScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextFormField),
          ),
          findsNothing,
        );
        final confirm = find.widgetWithText(FilledButton, 'Delete account');
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        await tester.tap(find.text('Keep account'));
        await tester.pumpAndSettle();
        expect(auth.deletions, 0);
        expect(auth.currentUser, isNotNull);
        await tester.tap(open);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pumpAndSettle();
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(auth.deletions, 1);
        expect(auth.currentUser, isNull);
        expect(find.byType(ProfileScreen), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final endSession in [false, true]) {
    _widgetTest(
      'delayed deletion failure stays visible${endSession ? ' after session expiry' : ' and permits retry'}',
      (tester) async {
        _viewport(tester, const Size(412, 915));
        final auth = _DelayedDeletionAuth()
          ..currentUser = _account
          ..endSessionOnFailure = endSession;
        final app = _controller(auth);
        await tester.pumpWidget(CarCareApp(controller: app));
        await tester.tap(find.byTooltip('Account profile'));
        await tester.pumpAndSettle();
        final profileState = tester.state(
          find.byWidgetPredicate(
            (widget) =>
                widget.runtimeType.toString() == '_ProfileScreenContent',
          ),
        );
        final open = find.widgetWithText(TextButton, 'Delete account');
        await tester.scrollUntilVisible(
          open,
          250,
          scrollable: find
              .descendant(
                of: find.byType(ProfileScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(open);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete account'));
        // Allow scanner teardown and a genuinely pending network operation to
        // rebuild the account gate while workspaceReady is false.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(auth.started.isCompleted, isTrue);
        expect(app.workspaceReady, isFalse);
        expect(profileState.mounted, isTrue);
        auth.deletion.completeError(
          const AuthException(
            'Deletion rejected by the server. Please try again.',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text(
              'Deletion rejected by the server. Please try again.',
            ),
          ),
          findsOneWidget,
        );
        if (endSession) {
          expect(find.byType(ProfileScreen), findsNothing);
        } else {
          expect(auth.currentUser, isNotNull);
          expect(app.workspaceReady, isTrue);
          await tester.pump(const Duration(seconds: 9));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            open,
            250,
            scrollable: find
                .descendant(
                  of: find.byType(ProfileScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(tester.widget<TextButton>(open).onPressed, isNotNull);
          expect(profileState.mounted, isTrue);
          auth.deletion = Completer<void>();
          await tester.tap(open);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(CheckboxListTile));
          await tester.pump();
          await tester.tap(find.widgetWithText(FilledButton, 'Delete account'));
          await tester.pump();
          expect(auth.deletions, 2);
          auth.deletion.complete();
          await tester.pumpAndSettle();
          expect(auth.currentUser, isNull);
          expect(find.byType(ProfileScreen), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  _widgetTest('signed-out launch and offline routes keep the guest banner', (
    tester,
  ) async {
    _viewport(tester, const Size(412, 915));
    final auth = _TestAuth();
    final app = _controller(auth);
    app.internet.online = false;
    const guestVehicle = Vehicle(
      id: 'guest-car',
      ownerId: LocalDatabase.guestOwnerId,
      plate: 'GUEST123',
      make: 'Proton',
      model: 'Saga',
      year: 2020,
      mileage: 12000,
    );
    await app.vehicles.save(app.ownerId, guestVehicle);
    await app.refresh();
    await tester.pumpWidget(CarCareApp(controller: app));
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsNothing);
    expect(find.text('Welcome to CarCare'), findsOneWidget);
    final banner = find.textContaining(
      'Signed out - offline features available.',
    );
    expect(banner, findsOneWidget);
    expect(find.textContaining('Offline ·'), findsNothing);
    expect(find.textContaining('Checking internet ·'), findsNothing);
    final statusBanner = find.byType(MaterialBanner);
    expect(
      tester.getTopLeft(statusBanner).dy,
      tester.getBottomLeft(find.byType(AppBar)).dy,
    );
    expect(
      tester.widget<MaterialBanner>(statusBanner).backgroundColor,
      Theme.of(tester.element(banner)).colorScheme.surfaceContainerHighest,
    );
    await tester.tap(find.text('Live Vehicle Telemetry'));
    await tester.pumpAndSettle();
    expect(find.text('Saved scanner: None'), findsOneWidget);
    expect(banner, findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI Health Summary'));
    await tester.pumpAndSettle();
    expect(find.byType(HealthScreen), findsOneWidget);
    expect(find.byType(AuthScreen), findsNothing);
    expect(banner, findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Service Intervals'));
    await tester.pumpAndSettle();
    expect(find.text('Correct odometer'), findsOneWidget);
    await tester.tap(find.text('Notifications').last);
    await tester.pumpAndSettle();
    expect(find.text('Refresh alerts'), findsOneWidget);
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    expect(find.text('Signed out'), findsOneWidget);
    expect(find.text('Sign out'), findsNothing);
    await tester.tap(find.text('Vehicle management'));
    await tester.pumpAndSettle();
    expect(find.text(guestVehicle.displayName), findsOneWidget);
    expect(find.byType(AuthScreen), findsNothing);
    expect(banner, findsOneWidget);
    expect(auth.logins, 0);
    expect(tester.takeException(), isNull);
  });

  _widgetTest(
    'profile and online destinations require sign-in and allow returning to guest mode',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _TestAuth();
      final app = _controller(auth);
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Account profile'));
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsNothing);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      for (final destination in <Widget>[
        BookingFormScreen(app: app),
        BookingFormScreen(app: app, emergency: true),
        BookingListScreen(app: app),
        CloudSyncScreen(app: app),
      ]) {
        unawaited(
          navigator.push<void>(MaterialPageRoute(builder: (_) => destination)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AuthScreen), findsOneWidget);
        expect(
          find.textContaining('Signed out - offline features available.'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(AuthScreen), findsNothing);
      }
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(auth.logins, 0);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest('booking continues with the account workspace after sign-in', (
    tester,
  ) async {
    _viewport(tester, const Size(412, 915));
    final auth = _TestAuth();
    final app = _controller(auth);
    await app.vehicles.save(_account.id, _vehicle);
    await app.vehicles.save(
      app.ownerId,
      const Vehicle(
        id: 'guest-car',
        ownerId: LocalDatabase.guestOwnerId,
        plate: 'GUEST123',
        make: 'Proton',
        model: 'Saga',
        year: 2020,
        mileage: 12000,
      ),
    );
    await app.refresh();
    await tester.pumpWidget(CarCareApp(controller: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Service Intervals'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create service appointment'));
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);
    final inputs = find.byType(TextFormField);
    await tester.enterText(inputs.at(0), 'pixel@example.com');
    await tester.enterText(inputs.at(1), 'Carcare!2026');
    final signIn = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsNothing);
    expect(find.text('Book maintenance'), findsOneWidget);
    expect(find.text(_vehicle.displayName), findsOneWidget);
    expect(app.selectedVehicle!.id, _vehicle.id);
    expect(app.workspaceReady, isTrue);
    expect(
      find.textContaining('Signed out - offline features available.'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  _widgetTest(
    'expired cloud sessions close pushed account routes and clear vehicle state',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _SessionAwareRemoteAuth()..currentUser = _account;
      final app = _controller(auth);
      await app.vehicles.save(_account.id, _vehicle);
      await app.refresh();
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => ProfileScreen(app: app)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('My profile'), findsOneWidget);
      auth.expire();
      await tester.pumpAndSettle();
      expect(find.text('My profile'), findsNothing);
      expect(find.byType(AuthScreen), findsNothing);
      expect(
        find.textContaining('Signed out - offline features available.'),
        findsOneWidget,
      );
      expect(app.vehicleList, isEmpty);
      expect(app.selectedVehicle, isNull);
      expect(app.diagnostics.boundOwnerId, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest('cloud login opens real recovery without offering activation', (
    tester,
  ) async {
    _viewport(tester, const Size(412, 915));
    final auth = _TestRemoteAuth();
    final app = _controller(auth);
    await tester.pumpWidget(CarCareApp(controller: app));
    await tester.tap(find.byTooltip('Account profile'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Local accounts work online and offline.'),
      findsNothing,
    );
    expect(find.textContaining('Resend activation email'), findsNothing);
    await tester.ensureVisible(find.text('Forgot password?'));
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
    expect(find.text('Recover your account'), findsOneWidget);
    expect(find.text('Password recovery unavailable'), findsNothing);
    expect(auth.currentUser, isNull);
    expect(auth.logins, 0);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  _widgetTest(
    'login offers Remember Me and explicitly unavailable local recovery',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _TestAuth();
      final app = _controller(auth);
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.tap(find.byTooltip('Account profile'));
      await tester.pumpAndSettle();
      expect(find.text('Remember me'), findsOneWidget);
      expect(find.text('Email address'), findsOneWidget);
      expect(
        find.textContaining('Local accounts work online and offline.'),
          findsNothing,
      );
      final forgot = find.text('Forgot password?');
      await tester.ensureVisible(forgot);
      await tester.tap(forgot);
      await tester.pumpAndSettle();
      expect(find.text('Password recovery unavailable'), findsOneWidget);
      expect(
        find.textContaining('No recovery email can be sent.'),
        findsOneWidget,
      );
      expect(auth.logins, 0);
      expect(auth.registrations, 0);
      await tester.tap(find.text('Understood'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest(
    'registration mismatch blocks writes and local signup signs in immediately',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _TestAuth();
      final app = _controller(auth);
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.tap(find.byTooltip('Account profile'));
      await tester.pumpAndSettle();
      final createLink = find.text('New to CarCare? Create an account');
      await tester.ensureVisible(createLink);
      await tester.tap(createLink);
      await tester.pumpAndSettle();
      final inputs = find.byType(TextFormField);
      expect(inputs, findsNWidgets(4));
      await tester.enterText(inputs.at(0), 'Pixel Owner');
      await tester.enterText(inputs.at(1), 'pixel@example.com');
      await tester.enterText(inputs.at(2), 'Carcare!2026');
      await tester.enterText(inputs.at(3), 'Different!2026');
      final create = find.widgetWithText(FilledButton, 'Create account');
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(find.text('Passwords must match.'), findsOneWidget);
      expect(auth.registrations, 0);
      await tester.enterText(inputs.at(3), 'Carcare!2026');
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(auth.registrations, 1);
      expect(auth.logins, 1);
      expect(auth.remembered, isFalse);
      expect(app.user?.email, 'pixel@example.com');
      expect(find.byType(AuthScreen), findsNothing);
      expect(find.text('My profile'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest('cloud signup opens the account using the registration session', (
    tester,
  ) async {
    final auth = _SignedInSignupAuth();
    await _submitCloudSignup(tester, auth);
    expect(auth.registrations, 1);
    expect(auth.logins, 0);
    expect(auth.currentUser?.email, 'pixel@example.com');
    expect(find.byType(AuthScreen), findsNothing);
    expect(find.text('My profile'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  _widgetTest(
    'email change explains activation after its profile route closes',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _ProfileVerificationAuth()..currentUser = _account;
      await tester.pumpWidget(CarCareApp(controller: _controller(auth)));
      await tester.tap(find.byTooltip('Account profile'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Changing your email signs you out'),
        findsNothing,
      );
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'changed@example.com',
      );
      final save = find.widgetWithText(FilledButton, 'Save profile');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(auth.currentUser, isNull);
      expect(find.byType(ProfileScreen), findsNothing);
      expect(
        find.textContaining(
          'Activate your account using the link in your email',
        ),
        findsOneWidget,
      );
    },
  );

  _widgetTest(
    'offline sign-in forwards Remember Me and enters the local customer shell',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _TestAuth();
      final app = _controller(auth);
      app.internet.online = false;
      await tester.pumpWidget(CarCareApp(controller: app));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Signed out - offline features available.'),
        findsOneWidget,
      );
      expect(find.textContaining('Offline ·'), findsNothing);
      await tester.tap(find.byTooltip('Account profile'));
      await tester.pumpAndSettle();
      final inputs = find.byType(TextFormField);
      await tester.enterText(inputs.at(0), 'pixel@example.com');
      await tester.enterText(inputs.at(1), 'Carcare!2026');
      await tester.ensureVisible(find.text('Remember me'));
      await tester.tap(find.text('Remember me'));
      await tester.pump();
      final signIn = find.widgetWithText(FilledButton, 'Sign in');
      await tester.ensureVisible(signIn);
      await tester.tap(signIn);
      await tester.pumpAndSettle();
      expect(auth.logins, 1);
      expect(auth.remembered, isTrue);
      expect(find.text('My profile'), findsOneWidget);
      expect(
        find.textContaining('Signed out - offline features available.'),
        findsNothing,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(
        find.text('Offline · all local features available'),
        findsNothing,
      );
      expect(find.text('Add vehicle'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  _widgetTest(
    'four customer destinations, vehicle selector and due service progress are coherent',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final app = _controller(_TestAuth(currentUser: _account));
      app.internet.online = false;
      app.vehicleList = [_vehicle, _secondVehicle];
      app.selectedVehicle = _vehicle;
      app.intervals = [
        MaintenanceInterval(
          id: 'oil',
          vehicleId: _vehicle.id,
          name: 'Engine oil',
          kmInterval: 5000,
          daysInterval: 0,
          baselineMileage: 50000,
          baselineDate: DateTime.now().subtract(const Duration(days: 30)),
        ),
      ];
      await tester.pumpWidget(CarCareApp(controller: app));
      final navigation = tester.widget<NavigationBar>(
        find.byType(NavigationBar),
      );
      expect(
        navigation.destinations.whereType<NavigationDestination>().map(
          (item) => item.label,
        ),
        ['Home', 'Service Intervals', 'Notifications', 'Settings'],
      );
      expect(
        find.byKey(const ValueKey('customer-vehicle-selector')),
        findsOneWidget,
      );
      expect(find.text('WXY1234'), findsOneWidget);
      expect(
        find.text('Offline · all local features available'),
        findsOneWidget,
      );
      expect(
        find.text('Offline recorded RPM explanations · limited scope'),
        findsOneWidget,
      );
      await tester.tap(find.text('Service Intervals'));
      await tester.pumpAndSettle();
      expect(find.text('Engine oil'), findsOneWidget);
      expect(find.text('remaining · Service due'), findsOneWidget);
      expect(find.text('0 km'), findsOneWidget);
      final progress = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(progress.value, 1.0);
      expect(find.text('Reset After Service'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(412, 915),
    const Size(1000, 800),
  ]) {
    _widgetTest(
      'customer home adapts to ${size.width.toInt()} pixel layout with enlarged text',
      (tester) async {
        _viewport(tester, size);
        final app = _controller(_TestAuth(currentUser: _account));
        app.vehicleList = [_vehicle];
        app.selectedVehicle = _vehicle;
        // Apply scaling inside a real MaterialApp's view so layout, not a fake
        // font metric, is exercised at accessibility text sizes.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.red),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.6)),
                child: CustomerShell(app: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.text('Hello, Pixel Owner'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
