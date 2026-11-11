import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../features/auth/auth_screen.dart';
import '../features/bookings/booking_screens.dart';
import '../features/bookings/bookings.dart';
import '../features/customer/customer_shell.dart';
import 'app_controller.dart';

class CarCareApp extends StatefulWidget {
  const CarCareApp({super.key, required this.controller});
  final AppController controller;
  @override
  State<CarCareApp> createState() => _CarCareAppState();
}

class _CarCareAppState extends State<CarCareApp> {
  final navigator = GlobalKey<NavigatorState>();
  bool _criticalPromptShown = false;
  int? _lastOwnerId;
  AppController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    _lastOwnerId = controller.user?.id;
    controller.addListener(_checkCriticalFault);
    _checkCriticalFault();
  }

  void _checkCriticalFault() {
    final ownerId = controller.user?.id;
    if (_lastOwnerId != null && ownerId != _lastOwnerId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          navigator.currentState?.popUntil((route) => route.isFirst);
        }
      });
    }
    _lastOwnerId = ownerId;
    if (!controller.diagnostics.severeFault) {
      _criticalPromptShown = false;
      return;
    }
    if (_criticalPromptShown || controller.user == null) return;
    _criticalPromptShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final dialogContext = navigator.currentState?.overlay?.context;
      if (!mounted ||
          dialogContext == null ||
          !controller.diagnostics.severeFault) {
        return;
      }
      final request = await showDialog<bool>(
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
            title: const Text('Severe vehicle fault reported'),
            content: SingleChildScrollView(
              child: Text(
                controller.bookings is PortalBookingRepository
                    ? 'Stop the vehicle when it is safe to do so. Would you like to request emergency workshop assistance? Review the details before sending.'
                    : 'Stop the vehicle when it is safe to do so. The ECU has reported a severe fault. Would you like to prepare an emergency service request? Dispatch requires a connected backend.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Acknowledge'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Prepare emergency request'),
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      await controller.diagnostics.acknowledgeFault();
      if (request == true &&
          mounted &&
          controller.user != null &&
          controller.selectedVehicle != null) {
        await navigator.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => BookingFormScreen(
              app: controller,
              emergency: true,
              triggeredByFault: true,
            ),
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    controller.removeListener(_checkCriticalFault);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final prefs = controller.prefs;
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
        title: 'CarCare',
        debugShowCheckedModeBanner: false,
        theme: theme(Brightness.light),
        darkTheme: theme(Brightness.dark),
        themeMode: switch (prefs.theme) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        locale: Locale(prefs.language),
        supportedLocales: const [Locale('en'), Locale('ms')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: controller.user == null
            ? AuthScreen(app: controller)
            : CustomerShell(
                key: ValueKey(controller.user!.id),
                app: controller,
              ),
      );
    },
  );
}
