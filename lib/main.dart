import 'package:flutter/material.dart';

import 'bluetooth/classic_transport.dart';
import 'ui/dashboard.dart';
import 'app/app_controller.dart';
import 'app/carcare_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CarCareBootstrap());
}

class CarCareBootstrap extends StatefulWidget {
  const CarCareBootstrap({super.key});
  @override
  State<CarCareBootstrap> createState() => _CarCareBootstrapState();
}

class _CarCareBootstrapState extends State<CarCareBootstrap> {
  AppController? app;
  late Future<AppController> startup = _start();

  Future<AppController> _start() async {
    final controller = app ??= AppController.supabase();
    await controller.initialize();
    return controller;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<AppController>(
    future: startup,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError) {
        return CarCareApp(controller: snapshot.data!);
      }
      return MaterialApp(
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.red),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: snapshot.hasError
                  ? Column(
mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'CarCare could not start. Check the account configuration, connection and local storage, then retry. Your local data has not been reset.',
                        ),
                        const SizedBox(height: 12),
                        Text('${snapshot.error}'),
                        FilledButton(
                          onPressed: () => setState(() => startup = _start()),
                          child: const Text('Retry'),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(),
            ),
          ),
        ),
      );
    },
  );
  @override
  void dispose() {
    app?.dispose();
    super.dispose();
  }
}

/// Task 1 diagnostic console remains available without replacing its workflows.
class CarCareDebugApp extends StatelessWidget {
  const CarCareDebugApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'CarCare OBD debug',
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.teal),
    home: Dashboard(transport: ClassicTransport()),
  );
}
