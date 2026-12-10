import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/common.dart';
import '../../app/app_controller.dart';
import 'bookings.dart';
import 'emergency_journey.dart';

class EmergencyTransportOptions extends StatelessWidget {
  const EmergencyTransportOptions({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });
  final TransportMethod value;
  final ValueChanged<TransportMethod> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LocalizedText('Transport method', style: Theme.of(context).textTheme.titleMedium),
      RadioGroup<TransportMethod>(
        groupValue: value.selection,
        onChanged: (method) {
          if (enabled && method != null) onChanged(method);
        },
        child: Column(
          children: [
            for (final method in [
              TransportMethod.drive,
              TransportMethod.workshopTow,
              TransportMethod.ownTow,
            ])
              RadioListTile<TransportMethod>(
                value: method,
                enabled: enabled,
                contentPadding: EdgeInsets.zero,
                title: Text(method.label),
                subtitle: Text(switch (method) {
                  TransportMethod.drive =>
                    "Arrive at the workshop under the vehicle's own power.",
                  TransportMethod.workshopTow =>
                    'Request towing services from the workshop.',
                  _ => 'Arrange towing through your own provider.',
                }),
              ),
          ],
        ),
      ),
    ],
  );
}

Future<void> showWorkshopNavigation(BuildContext context, Booking booking) {
  String? launchError;
  return showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, updateDialog) => AlertDialog(
        title: Text(
          booking.status == BookingStatus.approved
              ? '${booking.workshopName} accepted your request'
              : 'Navigate to ${booking.workshopName}',
        ),
        content: Text(
          EmergencyRouting.validCoordinates(
                booking.workshopLatitude,
                booking.workshopLongitude,
              )
              ? launchError ??
                    'Choose a navigation app for directions to the workshop.'
              : 'The workshop has not provided coordinates. Contact the workshop for directions.',
        ),
        actions: [
          for (final app in ['Waze', 'Google Maps'])
            TextButton(
              onPressed:
                  !EmergencyRouting.validCoordinates(
                    booking.workshopLatitude,
                    booking.workshopLongitude,
                  )
                  ? null
                  : () async {
                      final opened = await WorkshopNavigation.open(
                        booking,
                        app == 'Waze' ? 'waze' : 'google',
                      );
                      if (!context.mounted) return;
                      if (opened) {
                        Navigator.pop(context);
                      } else {
                        updateDialog(
                          () => launchError =
                              '$app could not be opened. Install the app or contact the workshop for directions.',
                        );
                      }
                    },
              child: Text(app),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LocalizedText('Close'),
          ),
        ],
      ),
    ),
  );
}

class EmergencyJourneyPanel extends StatelessWidget {
  const EmergencyJourneyPanel({
    super.key,
    required this.controller,
    required this.booking,
  });
  final EmergencyJourneyController controller;
  final Booking booking;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (booking.awaitingArrival) ...[
        if (controller.messages[booking.id] case final message?)
          MessageCard(message),
        Text(
          controller.isTerminated(booking)
              ? 'GPS tracking has ended for this request.'
              : !booking.locationConsent
              ? 'GPS sharing was not consented for this request.'
              : controller.automaticUpdates
              ? 'Automatic GPS Updates are on. Updates are shared every 1 to 5 minutes according to movement, subject to device permissions.'
              : 'Automatic GPS Updates are off. The initial location is shared once when available.',
        ),
        if (booking.eta == null)
          Text(
            booking.workshopId == null
                ? 'Arrival will be calculated after a workshop accepts.'
                : 'Arrival is unavailable. Check location access and retry the route.',
          ),
        if (booking.workshopId != null) ...[
          if (!controller.isTerminated(booking) && booking.locationConsent)
            AsyncAction(
              label: 'Refresh arrival estimate',
              action: () => controller.refresh(),
            ),
          AsyncAction(
            label: 'Navigate to workshop',
            icon: Icons.navigation_outlined,
            action: () => showWorkshopNavigation(context, booking),
          ),
        ],
      ],
    ],
  );
}

Future<bool> confirmEmergencyGpsSubmission(
  BuildContext context,
  AppController app,
) async {
  var saving = false;
  return await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, updateDialog) => ListenableBuilder(
            listenable: app,
            builder: (context, _) => AlertDialog(
              title: Text(
                app.prefs.automaticGpsUpdates
                    ? 'Automatic GPS Updates are on'
                    : 'Automatic GPS Updates are off',
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LocalizedText(
                    'Your initial GPS location will be shared once if permission is granted. Enable Automatic GPS Updates to keep your assigned workshop updated during this request. You can confirm with updates off.',
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const LocalizedText('Automatic GPS Updates'),
                    value: app.prefs.automaticGpsUpdates,
                    onChanged: saving
                        ? null
                        : (value) async {
                            updateDialog(() => saving = true);
                            try {
                              await app.savePreferences(
                                app.prefs.copyWith(automaticGpsUpdates: value),
                              );
                            } catch (error) {
                              if (context.mounted) showError(context, error);
                            } finally {
                              if (context.mounted) {
                                updateDialog(() => saving = false);
                              }
                            }
                          },
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () => Navigator.pop(context, false),
                  child: const LocalizedText('Cancel'),
                ),
                FilledButton(
                  onPressed: saving ? null : () => Navigator.pop(context, true),
                  child: const LocalizedText('Confirm'),
                ),
              ],
            ),
          ),
        ),
      ) ??
      false;
}
