import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../l10n/diagnostic_localization.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../auth/profile_screen.dart';
import '../bookings/booking_screens.dart';
import '../diagnostics/diagnostic_screens.dart';
import '../diagnostics/dtc_widgets.dart';
import '../diagnostics/dtc_presentation.dart';
import '../health/health_screen.dart';
import '../maintenance/maintenance_screens.dart';
import '../settings/settings_screen.dart';
import '../vehicles/vehicle_screens.dart';
import 'connection_status_banner.dart';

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
    Localizations.localeOf(context);
    final app = widget.app;
    Localizations.localeOf(context);
    final faultVehicle = app.diagnostics.boundVehicleId;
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
            tooltip: CarCareLocale.text('Account profile'),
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
            if (app.user != null)
              ConnectionStatusBanner(
                online: app.internet.online,
                message: app.internet.online == null
                    ? 'Checking internet · local features ready'
                    : app.internet.online == false
                    ? 'Offline · all local features available'
                    : app.offlineMode
                    ? 'Online · account service unavailable; local features available'
                    : 'Online · local data remains on this device',
              ),
            if (app.diagnostics.severeFault)
              MaterialBanner(
                leading: const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.red,
                ),
                content: DiagnosticText(app.diagnostics.criticalAlertText),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => DiagnosticScreen(app: app),
                      ),
                    ),
                    child: const LocalizedText('Diagnostic details'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await app.diagnostics.acknowledgeFault();
                    },
                    child: const LocalizedText('Acknowledge'),
                  ),
                  if (faultVehicle != null &&
                      app.diagnostics.boundOwnerId == app.ownerId &&
                      app.selectedVehicle?.id == faultVehicle)
                    FaultEmergencyAction(
                      app: app,
                      ownerId: app.ownerId,
                      vehicleId: faultVehicle,
                      presented: app.diagnostics.presentedCriticalFaults,
                    ),
                ],
              ),
            if (app.diagnostics.pendingCritical)
              MaterialBanner(
                leading: const Icon(Icons.warning_amber, color: Colors.red),
                content: Text(app.diagnostics.pendingCriticalText),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => DiagnosticScreen(app: app),
                      ),
                    ),
                    child: const LocalizedText('Diagnostic details'),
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
              tooltip: CarCareLocale.text('Create service appointment'),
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
            label: CarCareLocale.text('Home'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.car_repair_outlined),
            label: CarCareLocale.text('Service Intervals'),
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: app.notifications.any((n) => !n.read),
              child: const Icon(Icons.notifications_none),
            ),
            label: CarCareLocale.text('Notifications'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            label: CarCareLocale.text('Settings'),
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
        app.user == null
            ? 'Welcome to CarCare'
            : CarCareLocale.messages.helloUser(app.user!.name),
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
            child: const LocalizedText('Add vehicle'),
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
              tooltip: CarCareLocale.text('Update vehicle mileage'),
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
          label: const LocalizedText('Emergency service request'),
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
            LocalizedText(description, textAlign: TextAlign.center),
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
      RecordedDtcList(app: app),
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
        label: const LocalizedText('Service appointments & history'),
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
              color: item.isFault
                  ? dtcSeverityColor(item.body, critical: item.severe)
                  : null,
            ),
            title: Text(item.displayTitle),
            subtitle: Text(
              '${item.displayBody}\n${dateText(item.createdAt.toLocal())}',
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
