import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../l10n/app_localizations.dart';
import '../l10n/diagnostic_localization.dart';

import '../core/storage/local_database.dart';
import '../features/bookings/booking_screens.dart';
import '../features/bookings/emergency_journey_widgets.dart';
import '../features/customer/customer_shell.dart';
import '../features/diagnostics/diagnostic_screens.dart';
import 'app_controller.dart';

class CarCareApp extends StatefulWidget {
  const CarCareApp({super.key, required this.controller});
  final AppController controller;
  @override
  State<CarCareApp> createState() => _CarCareAppState();
}

class _CarCareAppState extends State<CarCareApp> with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  final scaffoldMessenger = GlobalKey<ScaffoldMessengerState>();
  ThemeData? _signedOutBannerTheme;
  String? _signedOutBannerLanguage;
  bool _criticalPromptShown = false;
  String? _lastCriticalPromptKey;
  bool _navigationPromptShown = false;
  int? _lastOwnerId;
  AppController get controller => widget.controller;
  ({int accent, String theme, String language, bool signedOut})
  get _appearanceSnapshot => (
    accent: controller.prefs.accentValue,
    theme: controller.prefs.theme,
    language: controller.prefs.language,
    signedOut: controller.user == null,
  );
  late final _appearance = ValueNotifier(_appearanceSnapshot);
  @override
  void initState() {
    super.initState();
    _lastOwnerId = controller.ownerId;
    controller.addListener(_checkCriticalFault);
    WidgetsBinding.instance.addObserver(this);
    controller.emergencyJourneys.addListener(_checkAcceptedEmergency);
    _checkCriticalFault();
  }

  void _checkCriticalFault() {
    _appearance.value = _appearanceSnapshot;
    final ownerId = controller.ownerId;
    controller.emergencyJourneys.activate(
      controller.user == null || !controller.workspaceReady ? null : ownerId,
    );
    if (_lastOwnerId != null &&
        ownerId != _lastOwnerId &&
        _lastOwnerId != LocalDatabase.guestOwnerId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          navigator.currentState?.popUntil((route) => route.isFirst);
        }
      });
    }
    _lastOwnerId = ownerId;
    if (!controller.diagnostics.severeFault) return;
    if (controller.diagnostics.boundOwnerId != ownerId ||
        controller.diagnostics.boundVehicleId != controller.selectedVehicle?.id) {
      return;
    }
    if (_lastCriticalPromptKey == controller.diagnostics.criticalAlertKey) {
      return;
    }
    if (_criticalPromptShown) return;
    _criticalPromptShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final dialogContext = navigator.currentState?.overlay?.context;
      if (!mounted ||
          dialogContext == null ||
          !controller.diagnostics.severeFault) {
        _criticalPromptShown = false;
        return;
      }
      final owner = controller.ownerId;
      final vehicle = controller.diagnostics.boundVehicleId;
      if (vehicle == null) {
        _criticalPromptShown = false;
        return;
      }
      if (controller.diagnostics.boundOwnerId != owner ||
          controller.selectedVehicle?.id != vehicle) {
        _criticalPromptShown = false;
        return;
      }
      final presented = controller.diagnostics.presentedCriticalFaults;
      _lastCriticalPromptKey = controller.diagnostics.criticalAlertKey;
      final message = controller.diagnostics.criticalAlertText;
      final acknowledge = await showDialog<bool>(
        context: dialogContext,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            icon: const Icon(
              Icons.warning_amber_rounded,
              color: Colors.red,
              size: 44,
            ),
            title: const LocalizedText('Critical vehicle fault'),
            content: SingleChildScrollView(child: DiagnosticText(message)),
            actions: [
              TextButton(
                onPressed: () => navigator.currentState?.push(
                  MaterialPageRoute<void>(
                    builder: (_) => DiagnosticScreen(app: controller),
                  ),
                ),
                child: const LocalizedText('Diagnostic details'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LocalizedText('Acknowledge'),
              ),
              FaultEmergencyAction(
                app: controller,
                ownerId: owner,
                vehicleId: vehicle,
                presented: presented,
                dismissDialog: true,
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      try {
        if (acknowledge == true &&
            controller.ownerId == owner &&
            controller.diagnostics.boundVehicleId == vehicle) {
          await controller.diagnostics.acknowledgeFault(presented: presented);
        }
      } finally {
        _criticalPromptShown = false;
        _checkCriticalFault();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    controller.emergencyJourneys.setForeground(
      state == AppLifecycleState.resumed,
    );
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (controller.prefs.language == 'system') {
      CarCareLocale.set('system');
      controller.diagnostics.updateLanguage('system');
      setState(() {});
    }
  }

  void _checkAcceptedEmergency() {
    final booking = controller.emergencyJourneys.acceptedBroadcast;
    if (!mounted || _navigationPromptShown || booking == null) return;
    _navigationPromptShown = true;
    final owner = controller.ownerId;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final context = navigator.currentState?.overlay?.context;
        if (!mounted ||
            context == null ||
            controller.ownerId != owner ||
            controller.emergencyJourneys.acceptedBroadcast?.remoteId !=
                booking.remoteId) {
          return;
        }
        await showWorkshopNavigation(context, booking);
        if (mounted && controller.ownerId == owner) {
          await controller.emergencyJourneys.acknowledgeNavigation(booking);
        }
      } finally {
        _navigationPromptShown = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _updateSignedOutBanner(ThemeData theme) {
    // The messenger keeps the notice below each route's app bar as users navigate.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = scaffoldMessenger.currentState;
      if (messenger == null) return;
      if (controller.user != null) {
        if (_signedOutBannerTheme != null) {
          messenger.removeCurrentMaterialBanner();
          _signedOutBannerTheme = null;
        }
        return;
      }
      if (_signedOutBannerTheme == theme && _signedOutBannerLanguage == CarCareLocale.tag) return;
      if (_signedOutBannerTheme != null) {
        messenger.removeCurrentMaterialBanner();
      }
      _signedOutBannerTheme = theme;
      _signedOutBannerLanguage = CarCareLocale.tag;
      messenger.showMaterialBanner(
        MaterialBanner(
          elevation: 0,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          dividerColor: Colors.transparent,
          // The empty action occupies 16px, completing the 20px trailing inset.
          padding: const EdgeInsets.fromLTRB(20, 8, 4, 8),
          minActionBarHeight: 0,
          actions: const [SizedBox.shrink()],
          content: Row(
            children: [
              const Icon(Icons.person_off_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: LocalizedText(
                  'Signed out - offline features available. Data is saved on this device.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  @override
  void dispose() {
    controller.removeListener(_checkCriticalFault);
    controller.emergencyJourneys.removeListener(_checkAcceptedEmergency);
    WidgetsBinding.instance.removeObserver(this);
    _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _appearance,
    builder: (context, _) {
      final prefs = controller.prefs;
      CarCareLocale.set(prefs.language);
      final seed = Color(prefs.accentValue);
      ThemeData theme(Brightness brightness) => ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorSchemeSeed: seed,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
        cardTheme: const CardThemeData(
          margin: EdgeInsets.symmetric(vertical: 6),
        ),
      );
      return MaterialApp(
        navigatorKey: navigator,
        scaffoldMessengerKey: scaffoldMessenger,
        title: 'CarCare',
        debugShowCheckedModeBanner: false,
        theme: theme(Brightness.light),
        darkTheme: theme(Brightness.dark),
        themeMode: switch (prefs.theme) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        locale: CarCareLocale.parse(prefs.language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) {
          _updateSignedOutBanner(Theme.of(context));
          return child!;
        },
        home: ListenableBuilder(
          listenable: controller,
          builder: (context, _) =>
              CustomerShell(key: ValueKey(controller.ownerId), app: controller),
        ),
      );
    },
  );
}
