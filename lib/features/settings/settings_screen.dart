import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../auth/profile_screen.dart';
import '../bookings/booking_screens.dart';
import '../diagnostics/diagnostic_screens.dart';
import '../vehicles/vehicle_screens.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => ContentList(
    children: [
      const SectionTitle('Settings'),
      Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('Account & profile'),
              subtitle: Text(app.user!.email),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ProfileScreen(app: app),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.directions_car_outlined),
              title: const Text('Vehicle management'),
              subtitle: Text('${app.vehicleList.length} vehicles'),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => VehicleListScreen(app: app),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.bluetooth),
              title: const Text('Scanner management'),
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
              title: const Text('Bookings & emergency drafts'),
              onTap: app.selectedVehicle == null
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => BookingListScreen(app: app),
                      ),
                    ),
            ),
          ],
        ),
      ),
      const SectionTitle('Appearance'),
      DropdownButtonFormField<String>(
        initialValue: app.prefs.theme,
        decoration: const InputDecoration(labelText: 'Theme'),
        items: [
          for (final theme in ['system', 'light', 'dark'])
            DropdownMenuItem(
              value: theme,
              child: Text(theme[0].toUpperCase() + theme.substring(1)),
            ),
        ],
        onChanged: (value) async {
          if (value != null) {
            await app.savePreferences(app.prefs.copyWith(theme: value));
          }
        },
      ),
      const SizedBox(height: 16),
      const Text('Preferred accent colour'),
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
              label: Text(entry.key),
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
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Device notifications'),
        subtitle: const Text(
          'Critical fault alerts remain enabled. Device permissions and sound settings apply.',
        ),
        value: app.prefs.notifications,
        onChanged: (value) async {
          try {
            if (value) {
              final granted = await app.deviceNotifications.requestPermission();
              if (!granted) {
                throw StateError(
                  'Notification permission not granted. Enable it in Android Settings.',
                );
              }
            }
            await app.savePreferences(app.prefs.copyWith(notifications: value));
          } catch (error) {
            if (context.mounted) showError(context, error);
          }
        },
      ),
      DropdownButtonFormField<String>(
        initialValue: app.prefs.language,
        decoration: const InputDecoration(labelText: 'Language preference'),
        items: const [
          DropdownMenuItem(value: 'en', child: Text('English')),
          DropdownMenuItem(value: 'ms', child: Text('Bahasa Melayu')),
        ],
        onChanged: (value) async {
          if (value != null) {
            await app.savePreferences(app.prefs.copyWith(language: value));
          }
        },
      ),
      const MessageCard(
        'Language preference changes the main navigation and platform controls. Diagnostic explanations and detailed forms currently use English.',
      ),
      const SectionTitle('Privacy & integrations'),
      const MessageCard(
        'Accounts and records are local to this device. Email verification/recovery, workshop directory, remote service resets, dispatch and AI inference require their respective integrations. Location is requested only after explicit consent in an emergency draft.',
      ),
      AsyncAction(label: 'Sign out', icon: Icons.logout, action: app.logout),
    ],
  );
}
