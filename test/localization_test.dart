import 'dart:convert';
import 'dart:io';

import 'package:carcare_mobileapp/core/widgets/common.dart';
import 'package:carcare_mobileapp/features/bookings/service_request_checklist.dart';
import 'package:carcare_mobileapp/features/diagnostics/dtc_catalog.dart';
import 'package:carcare_mobileapp/features/diagnostics/fault_notifications.dart';
import 'package:carcare_mobileapp/features/diagnostics/background_diagnostics.dart';
import 'package:carcare_mobileapp/features/health/health_narrative.dart';
import 'package:carcare_mobileapp/features/health/localized_health_narrative.dart';
import 'package:carcare_mobileapp/features/settings/notifications.dart';
import 'package:carcare_mobileapp/features/settings/preferences.dart';
import 'package:carcare_mobileapp/l10n/app_localizations.dart';
import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_record_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    CarCareLocale.set('en');
    await CarCareLocale.initialize();
    await DtcCatalog.load();
  });
  tearDown(() => CarCareLocale.set('en'));

  test(
    'background locale messages update the worker without stopping its scanner',
    () {
      final task = CarCareDiagnosticsTask();
      task.onReceiveData({'action': 'locale', 'language': 'ms_MY'});
      expect(CarCareLocale.tag, 'ms_MY');
      task.onReceiveData({'action': 'locale', 'language': 'en_MY'});
      expect(CarCareLocale.tag, 'en_MY');
    },
  );

  test(
    'Malay critical Android notification retains insistent alarm behaviour',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'initialize' ? true : null;
      });
      try {
        CarCareLocale.set('ms');
        await FaultNotifications.show(
          'Critical vehicle fault',
          DtcCatalog.lookup('P0217').metadataText,
          severe: true,
        );
        final call =
            calls.singleWhere((c) => c.method == 'show').arguments as Map;
        expect(call['title'], 'Kerosakan kenderaan kritikal');
        expect(call['body'], contains('P0217'));
        expect(call['body'], contains('Berhenti'));
        final settings = call['platformSpecifics'] as Map;
        expect(settings['additionalFlags'], [4]);
        expect(settings['ongoing'], isTrue);
        expect(settings['autoCancel'], isFalse);
        expect(calls.where((c) => c.method == 'cancel'), isEmpty);
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('resource parity, nonempty translations and placeholder parity', () {
    final en =
        jsonDecode(File('lib/l10n/app_en_MY.arb').readAsStringSync()) as Map;
    final ms =
        jsonDecode(File('lib/l10n/app_ms_MY.arb').readAsStringSync()) as Map;
    expect(en.keys.toSet(), ms.keys.toSet());
    for (final key in en.keys.where((k) => !k.startsWith('@'))) {
      expect((ms[key] as String).trim(), isNotEmpty, reason: key);
      final pattern = RegExp(r'\{\w+\}');
      expect(
        pattern.allMatches(ms[key]).map((m) => m[0]).toSet(),
        pattern.allMatches(en[key]).map((m) => m[0]).toSet(),
        reason: key,
      );
    }
  });

  test('device language resolution and legacy preference migration', () {
    expect(
      CarCareLocale.resolve(const Locale('ms', 'SG')),
      const Locale('ms', 'MY'),
    );
    expect(
      CarCareLocale.resolve(const Locale('zh', 'MY')),
      const Locale('en', 'MY'),
    );
    expect(CarCareLocale.parse('ms_MY'), const Locale('ms', 'MY'));
    expect(CarCareLocale.parse('en_MY'), const Locale('en', 'MY'));
    expect(AppPreferences.fromJson({}).language, 'system');
    CarCareLocale.set('ms');
    expect(CarCareLocale.text('Settings'), 'Tetapan');
    expect(CarCareLocale.text('Unmapped app message'), 'Unmapped app message');
  });

  test('language preference persists for guest and account without changing payloads', () async {
    final store = MemoryRecordStore();
    final repo = LocalPreferencesRepository(store);
    await repo.save(0, const AppPreferences(language: 'ms'));
    await repo.save(12, const AppPreferences(language: 'en_MY'));
    final reopened = LocalPreferencesRepository(store);
    expect((await reopened.load(0)).language, 'ms');
    expect((await reopened.load(12)).language, 'en_MY');
    expect(
      () => repo.save(0, const AppPreferences(language: 'invalid')),
      throwsArgumentError,
    );
  });

  test(
    'offline DTC and historical warnings keep canonical safety fields intact',
    () {
      final fault = DtcCatalog.lookup('P0217');
      final original = fault.metadataText;
      final drive = fault.drive;
      final notification = AppNotification(
        id: 'one',
        title: 'Critical fault warning',
        body: original,
        createdAt: DateTime(2026),
        severe: true,
        type: 'fault',
      );
      CarCareLocale.set('ms');
      expect(fault.localizedDescription, contains('suhu enjin'));
      expect(fault.localizedDetailsText, contains('Berhenti'));
      expect(notification.displayTitle, 'Amaran kerosakan kritikal');
      expect(notification.displayBody, contains('P0217'));
      expect(notification.toJson()['body'], original);
      expect(fault.drive, drive);
      expect(fault.severe, isTrue);
      expect(DtcCatalog.entryCount, 1387);
    },
  );

  test(
    'historical maintenance metadata rerenders without translating a user name',
    () {
      final item = AppNotification.create(
        title: 'English title',
        body: 'English body',
        type: 'maintenance',
        messageData: {
          'name': 'My custom oil service',
          'plate': 'ABC 123',
          'due': true,
        },
      );
      final saved = AppNotification.fromJson(item.toJson());
      CarCareLocale.set('ms');
      expect(saved.displayTitle, 'My custom oil service: Servis diperlukan');
      expect(saved.displayBody, contains('ABC 123: servis diperlukan'));
      expect(saved.title, 'English title');
    },
  );

  test('booking generated heading changes but user notes and item names remain unchanged', () {
    CarCareLocale.set('ms');
    expect(
      serviceRequestNotes({'id': 'My service'}, 'Keep my exact note.'),
      'Item penyelenggaraan dipilih:\n- My service\n\nKeep my exact note.',
    );
  });

  test(
    'reviewed health rendering preserves facts and urgent safety guidance',
    () {
      const facts = HealthNarrativeFacts(
        vehicle: 'My car',
        rpm: HealthNarrativeReading(1450, 'recorded'),
        fuel: HealthNarrativeReading(35, 'stale'),
        codes: ['P0217'],
        urgent: true,
      );
      final english = HealthNarrative.render(facts);
      CarCareLocale.set('ms');
      final malay = localizedHealthNarrative(facts);
      expect(malay, contains('Berhenti di tempat yang selamat'));
      expect(malay, contains('P0217'));
      expect(malay, contains('1450 rpm'));
      expect(malay, contains('35%'));
      expect(HealthNarrative.render(facts), english);
    },
  );

  test('Malaysian date, number and MYR conventions', () {
    CarCareLocale.set('ms_MY');
    expect(dateText(DateTime(2026, 12, 3, 14, 5)), contains('2026'));
    expect(CarCareLocale.number(1234.5, decimals: 1), '1,234.5');
    expect(CarCareLocale.currency(12.5), 'MYR 12.50');
  });

  testWidgets(
    'switch on an open route preserves navigation and typed input at large text scale',
    (tester) async {
      final locale = ValueNotifier(const Locale('en', 'MY'));
      final navigator = GlobalKey<NavigatorState>();
      final input = TextEditingController();
      await tester.pumpWidget(
        ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (context, value, child) => MaterialApp(
            navigatorKey: navigator,
            locale: value,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: const Scaffold(body: LocalizedText('Home')),
          ),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const LocalizedText('Settings')),
            body: MediaQuery.withClampedTextScaling(
              minScaleFactor: 2,
              maxScaleFactor: 2,
              child: ListView(
                children: [
                  FormFieldInput(input, 'Full name'),
                  const LocalizedText('Critical vehicle fault'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField),
        'Do not clear this input',
      );
      CarCareLocale.set('ms');
      locale.value = const Locale('ms', 'MY');
      await tester.pumpAndSettle();
      expect(find.text('Tetapan'), findsOneWidget);
      expect(find.text('Nama penuh'), findsOneWidget);
      expect(input.text, 'Do not clear this input');
      expect(navigator.currentState!.canPop(), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      input.dispose();
      locale.dispose();
    },
  );
}
