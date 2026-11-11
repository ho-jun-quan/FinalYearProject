import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../auth/profile_screen.dart';
import '../bookings/booking_screens.dart';
import '../bookings/bookings.dart';
import '../diagnostics/diagnostic_screens.dart';
import '../health/health_screen.dart';
import '../maintenance/maintenance_screens.dart';
import '../settings/settings_screen.dart';
import '../vehicles/vehicle_screens.dart';

class CustomerShell extends StatefulWidget {
  const CustomerShell({super.key, required this.app});
  final AppController app;
  @override
  State<CustomerShell> createState() => _CustomerShellState();
}

class _CustomerShellState extends State<CustomerShell> {
  int tab = 0;
  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final malay = app.prefs.language == 'ms';
    return Scaffold(
      appBar: AppBar(
        title: app.vehicleList.isEmpty
            ? const Text('CarCare')
            : DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('customer-vehicle-selector'),
                  value: app.selectedVehicle?.id,
                  isExpanded: true,
                  items: [
                    for (final vehicle in app.vehicleList)
                      DropdownMenuItem(
                        value: vehicle.id,
                        child: Text(
                          vehicle.plate,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) async {
                    if (value == null) return;
                    try {
                      await app.selectVehicle(value);
                    } catch (error) {
                      if (context.mounted) showError(context, error);
                    }
                  },
                ),
              ),
        actions: [
          IconButton(
            tooltip: 'Account profile',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => ProfileScreen(app: app)),
            ),
            icon: const Icon(Icons.account_circle_outlined),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Semantics(
              liveRegion: true,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 8,
                ),
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: Row(
                  children: [
                    Icon(
                      !app.offlineMode && app.internet.online == true
                          ? Icons.cloud_done_outlined
                          : Icons.cloud_off_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        app.offlineMode && app.internet.online != false
                            ? 'Offline · account service unavailable; local features available'
                            : app.internet.online == null
                            ? 'Checking internet · local features ready'
                            : app.internet.online!
                            ? 'Online · local data remains on this device'
                            : 'Offline · all local features available',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (app.diagnostics.severeFault)
              MaterialBanner(
                leading: const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.red,
                ),
                content: Text(
                  app.bookings is PortalBookingRepository
                      ? 'Severe ECU fault reported. Stop safely. You can review and send an emergency workshop request.'
                      : 'Severe ECU fault reported. Stop the vehicle when safe. Emergency dispatch is not connected.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => BookingFormScreen(
                          app: app,
                          emergency: true,
                          triggeredByFault: true,
                        ),
                      ),
                    ),
                    child: const Text('Emergency draft'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await app.diagnostics.acknowledgeFault();
                    },
                    child: const Text('Acknowledge'),
                  ),
                ],
              ),
            Expanded(
              child: switch (tab) {
                0 => _Home(app: app),
                1 => MaintenanceView(app: app),
                2 => _Notifications(app: app),
                _ => SettingsView(app: app),
              },
            ),
          ],
        ),
      ),
      floatingActionButton: tab == 1 && app.selectedVehicle != null
          ? FloatingActionButton(
              tooltip: 'Create service appointment',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => BookingFormScreen(app: app),
                ),
              ),
              child: const Icon(Icons.add),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: (value) {
          setState(() => tab = value);
          if (value == 2) {
            app.refresh().catchError((Object error) {
              if (context.mounted) showError(context, error);
            });
          }
        },
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home),
            label: malay ? 'Utama' : 'Home',
          ),
          NavigationDestination(
            icon: const Icon(Icons.car_repair_outlined),
            label: malay ? 'Selang Servis' : 'Service Intervals',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: app.notifications.any((n) => !n.read),
              child: const Icon(Icons.notifications_none),
            ),
            label: malay ? 'Notifikasi' : 'Notifications',
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            label: malay ? 'Tetapan' : 'Settings',
          ),
        ],
      ),
    );
  }
}

class _Home extends StatelessWidget {
  const _Home({required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => ContentList(
    children: [
      Text(
        'Hello, ${app.user!.name}',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const SizedBox(height: 8),
      if (app.selectedVehicle == null)
        MessageCard(
          'Add your first vehicle to start monitoring and planning maintenance.',
          icon: Icons.directions_car_outlined,
          action: FilledButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => VehicleFormScreen(app: app),
              ),
            ),
            child: const Text('Add vehicle'),
          ),
        )
      else ...[
        Card(
          child: ListTile(
            leading: const Icon(Icons.directions_car),
            title: Text(app.selectedVehicle!.displayName),
            subtitle: Text(
              '${app.selectedVehicle!.year} · ${app.selectedVehicle!.estimatedOdometerKm.toStringAsFixed(1)} km (${app.selectedVehicle!.mileageEstimated ? 'estimated' : 'manual'})',
            ),
            trailing: IconButton(
              tooltip: 'Update vehicle mileage',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      VehicleFormScreen(app: app, vehicle: app.selectedVehicle),
                ),
              ),
            ),
          ),
        ),
        _ModuleCard(
          title: 'Live Vehicle Telemetry',
          description: app.diagnostics.controller.ready
              ? 'Connected · real ECU readings'
              : 'Connect your saved Bluetooth OBD2 scanner',
          icon: Icons.speed_outlined,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => DiagnosticScreen(app: app)),
          ),
        ),
        _ModuleCard(
          title: 'AI Health Summary',
          description: 'Offline recorded RPM explanations · limited scope',
          icon: Icons.health_and_safety_outlined,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => HealthScreen(app: app)),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => BookingFormScreen(app: app, emergency: true),
            ),
          ),
          icon: const Icon(Icons.emergency_outlined),
          label: const Text('Emergency service request'),
        ),
        Text(
          app.bookings is PortalBookingRepository
              ? 'Submitted requests await workshop acceptance. Assistance is not confirmed until a workshop responds.'
              : 'Emergency requests are local drafts until a dispatch backend is connected.',
          textAlign: TextAlign.center,
        ),
      ],
    ],
  );
}

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.title,
    required this.description,
    required this.icon,
    required this.onTap,
  });
  final String title, description;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          children: [
            Icon(icon, size: 44, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(description, textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}

class _Notifications extends StatelessWidget {
  const _Notifications({required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => ContentList(
    children: [
      const SectionTitle('Notifications'),
      AsyncAction(
        label: 'Refresh alerts',
        icon: Icons.refresh,
        action: app.refresh,
      ),
      OutlinedButton.icon(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => BookingListScreen(app: app)),
        ),
        icon: const Icon(Icons.event_note),
        label: const Text('Service appointments & history'),
      ),
      if (app.notifications.isEmpty)
        const MessageCard(
          'No alerts yet. Service reminders and reported vehicle faults will appear here.',
        ),
      for (final item in app.notifications)
        Card(
          child: ListTile(
            leading: Icon(
              item.read
                  ? Icons.notifications_none
                  : Icons.notifications_active_outlined,
            ),
            title: Text(item.title),
            subtitle: Text(
              '${item.body}\n${dateText(item.createdAt.toLocal())}',
            ),
            isThreeLine: true,
            onTap: () async {
              await app.notificationRepository.markRead(app.ownerId, item.id);
              await app.refresh();
            },
          ),
        ),
      if (app.notifications.isNotEmpty)
        AsyncAction(
          label: 'Clear notification history',
          icon: Icons.clear_all,
          action: () async {
            if (!await confirmAction(
              context,
              'Clear notification history?',
              'This only clears local alert history; it does not clear vehicle fault codes.',
            )) {
              return;
            }
            await app.notificationRepository.clear(app.ownerId);
            await app.refresh();
          },
        ),
    ],
  );
}
