import 'dart:async';

import 'package:carcare_mobileapp/app/app_controller.dart';
import 'package:carcare_mobileapp/app/carcare_app.dart';
import 'package:carcare_mobileapp/core/connectivity/internet_monitor.dart';
import 'package:carcare_mobileapp/core/notifications/notification_gateway.dart';
import 'package:carcare_mobileapp/core/storage/local_database.dart';
import 'package:carcare_mobileapp/features/auth/auth_repository.dart';
import 'package:carcare_mobileapp/features/auth/profile_screen.dart';
import 'package:carcare_mobileapp/features/diagnostics/diagnostics_monitor.dart';
import 'package:carcare_mobileapp/features/diagnostics/telemetry_repository.dart';
import 'package:carcare_mobileapp/features/maintenance/maintenance.dart';
import 'package:carcare_mobileapp/features/customer/customer_shell.dart';
import 'package:carcare_mobileapp/features/vehicles/vehicles.dart';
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
  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) async {}
  @override
  Future<void> deleteAccount(String password) async {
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

void main() {
  sqfliteFfiInit();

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
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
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
    expect(
      find.textContaining('Local accounts work online and offline.'),
      findsNothing,
    );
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
      expect(find.text('Remember me'), findsOneWidget);
      expect(find.text('Email address'), findsOneWidget);
      expect(
        find.textContaining('Local accounts work online and offline.'),
        findsOneWidget,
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
    'registration mismatch blocks writes and successful signup does not imply verification',
    (tester) async {
      _viewport(tester, const Size(412, 915));
      final auth = _TestAuth();
      final app = _controller(auth);
      await tester.pumpWidget(CarCareApp(controller: app));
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
      expect(auth.logins, 0);
      expect(auth.currentUser, isNull);
      expect(
        find.textContaining('No verification email was sent.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(tester.takeException(), isNull);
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
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(
        find.text('Offline · all local features available'),
        findsOneWidget,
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
      expect(find.text('Reset after service'), findsOneWidget);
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
