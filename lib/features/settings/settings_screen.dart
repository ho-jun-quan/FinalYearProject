import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../auth/profile_screen.dart';
import '../auth/auth_repository.dart';
import '../bookings/booking_screens.dart';
import '../diagnostics/diagnostic_screens.dart';
import '../vehicles/vehicle_screens.dart';
import 'cloud_sync_screen.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => ContentList(
      children: [
        const SectionTitle('Settings'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.person_outline),
                title: const LocalizedText('Account & profile'),
                subtitle: Text(app.user?.email ?? 'Signed out'),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => ProfileScreen(app: app),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.directions_car_outlined),
                title: const LocalizedText('Vehicle management'),
                subtitle: Text(CarCareLocale.messages.vehicleCount(app.vehicleList.length.toString())),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => VehicleListScreen(app: app),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.bluetooth),
                title: const LocalizedText('Scanner management'),
                subtitle: Text(
                  app.selectedVehicle?.scannerName ??
                      'Select a vehicle and assign its scanner',
                ),
                onTap: app.selectedVehicle == null
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => DiagnosticScreen(app: app),
                        ),
                      ),
              ),
              ListTile(
                leading: const Icon(Icons.event_note),
                title: const LocalizedText('Bookings & emergency drafts'),
                onTap: app.selectedVehicle == null
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => BookingListScreen(app: app),
                        ),
                      ),
              ),
              if (app.cloudSync != null)
                ListTile(
                  leading: const Icon(Icons.cloud_sync_outlined),
                  title: const LocalizedText('Cloud sync'),
                  subtitle: Text(
                    app.user == null
                        ? 'Sign in to sync your account records'
                        : app.cloudSync!.status,
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => CloudSyncScreen(app: app),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SectionTitle('Appearance'),
        DropdownButtonFormField<String>(
          initialValue: app.prefs.theme,
          decoration: InputDecoration(labelText: CarCareLocale.text('Theme')),
          items: [
            for (final theme in ['system', 'light', 'dark'])
              DropdownMenuItem(
                value: theme,
                child: LocalizedText(theme[0].toUpperCase() + theme.substring(1)),
              ),
          ],
          onChanged: (value) async {
            if (value != null) {
              await app.savePreferences(app.prefs.copyWith(theme: value));
            }
          },
        ),
        const SizedBox(height: 16),
        const LocalizedText('Preferred accent colour'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in <String, int>{
              'Red': 0xffc62828,
              'Blue': 0xff1565c0,
              'Green': 0xff2e7d32,
              'Purple': 0xff6a1b9a,
              'Orange': 0xffa34a00,
            }.entries)
              ChoiceChip(
                selectedColor: Color(entry.value).withValues(alpha: .2),
                avatar: Icon(Icons.circle, color: Color(entry.value), size: 18),
                label: LocalizedText(entry.key),
                selected: app.prefs.accentValue == entry.value,
                onSelected: (_) async {
                  await app.savePreferences(
                    app.prefs.copyWith(accentValue: entry.value),
                  );
                },
              ),
          ],
        ),
        const SectionTitle('Preferences'),
        _BackgroundMonitoringSwitch(app: app),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const LocalizedText('Automatic GPS Updates'),
          subtitle: const LocalizedText(
            'Share emergency journey updates with the assigned workshop, including in the background when device permissions allow.',
          ),
          value: app.prefs.automaticGpsUpdates,
          onChanged: (value) async {
            try {
              await app.savePreferences(
                app.prefs.copyWith(automaticGpsUpdates: value),
              );
            } catch (error) {
              if (context.mounted) showError(context, error);
            }
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const LocalizedText('Device notifications'),
          subtitle: const LocalizedText(
            'Critical fault alerts remain enabled. Device permissions and sound settings apply.',
          ),
          value: app.prefs.notifications,
          onChanged: (value) async {
            try {
              if (value) {
                final granted = await app.deviceNotifications
                    .requestPermission();
                if (!granted) {
                  throw StateError(
                    'Notification permission not granted. Enable it in Android Settings.',
                  );
                }
              }
              await app.savePreferences(
                app.prefs.copyWith(notifications: value),
              );
            } catch (error) {
              if (context.mounted) showError(context, error);
            }
          },
        ),
        DropdownButtonFormField<String>(
          initialValue: app.prefs.language.split('_').first,
          decoration: InputDecoration(labelText: CarCareLocale.text('Language preference')),
          items: const [
            DropdownMenuItem(value: 'system', child: LocalizedText('System')),
            DropdownMenuItem(value: 'en', child: Text('English')),
            DropdownMenuItem(value: 'ms', child: Text('Bahasa Melayu')),
          ],
          onChanged: (value) async {
            if (value != null) {
              await app.savePreferences(app.prefs.copyWith(language: value));
            }
          },
        ),
        const SectionTitle('Privacy & integrations'),
        MessageCard(
          app.auth is RemoteAccountRepository
              ? 'Your account profile is saved online. Submitted appointments, their vehicle details and diagnostic snapshots are shared with recipient workshops. Unsent drafts remain on this device. GPS is shared only with consent. Workshop acceptance is required before assistance is confirmed. Remote maintenance resets require a separate integration.'
              : 'Accounts and records are local to this device. Recorded RPM explanations run offline on supported devices and do not provide a general health diagnosis. Email verification/recovery, workshop directory, remote service resets and dispatch require their respective integrations. Location is requested only after explicit consent in an emergency draft.',
        ),
        if (app.user != null)
          AsyncAction(
            label: 'Sign out',
            icon: Icons.logout,
            action: app.logout,
          ),
      ],
    ),
  );
}

class _BackgroundMonitoringSwitch extends StatefulWidget {
  const _BackgroundMonitoringSwitch({required this.app});

  final AppController app;

  @override
  State<_BackgroundMonitoringSwitch> createState() =>
      _BackgroundMonitoringSwitchState();
}

class _BackgroundMonitoringSwitchState
    extends State<_BackgroundMonitoringSwitch> {
  bool _changing = false;

  Future<void> _setEnabled(bool enabled) async {
    final monitor = widget.app.diagnostics;
    setState(() => _changing = true);
    try {
      if (enabled) {
        final confirmed = await confirmAction(
          context,
          'Enable background monitoring?',
          'Android will show a persistent notification while this selected scanner is monitored. It uses battery and can be stopped in the notification. Closing the task or force-stopping ends monitoring.',
        );
        if (confirmed && mounted) await monitor.startBackground();
      } else {
        await monitor.stopBackground();
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final monitor = widget.app.diagnostics;
    final enabled = monitor.backgroundRequested;
    final hasScanner =
        widget.app.selectedVehicle?.scannerAddress?.isNotEmpty == true;
    final error = enabled && !monitor.backgroundEnabled ? monitor.error : null;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const LocalizedText('Background monitoring'),
      subtitle: LocalizedText(
        error ??
            (enabled || hasScanner
                ? 'Monitor the selected vehicle when CarCare is not visible.'
                : 'Select a vehicle and assign its scanner'),
      ),
      value: enabled,
      onChanged: !_changing &&
              !monitor.backgroundChanging &&
              (enabled || hasScanner)
          ? _setEnabled
          : null,
    );
  }
}
