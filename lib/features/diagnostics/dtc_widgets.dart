import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../l10n/diagnostic_localization.dart';

import '../../app/app_controller.dart';
import 'diagnostics_monitor.dart';
import 'telemetry_repository.dart';
import 'dtc_presentation.dart';

/// Current reference metadata is resolved on read, including historical scans.
class RecordedDtcList extends StatelessWidget {
  const RecordedDtcList({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final vehicle = app.selectedVehicle;
    if (vehicle == null) return const SizedBox.shrink();
    return FutureBuilder<FaultSnapshot?>(
      future: app.telemetry.latestScan(app.ownerId, vehicle.id),
      builder: (context, result) {
        if (result.hasError) {
          return Text('Diagnostic records unavailable: ${result.error}');
        }
        final snapshot = result.data;
        if (snapshot == null) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const LocalizedText(
              'Detected DTCs',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            Text('Last successful scan: ${snapshot.timestamp.toLocal()}'),
            if (snapshot.definitions.isEmpty)
              const LocalizedText('No DTCs reported.'),
            for (final fault in snapshot.definitions)
              Card(
                child: ListTile(
                  leading: Icon(
                    fault.severe ? Icons.warning_amber : Icons.info_outline,
                    color: dtcSeverityColor(
                      fault.detailsText,
                      critical: fault.severe,
                    ),
                  ),
                  title: Text('${fault.code} · ${fault.localizedDescription}'),
                  subtitle: DiagnosticText(
                    [
                      dtcSummaryText(fault.detailsText),
                      if (fault.severe)
                        DiagnosticsMonitor.criticalMessage([fault]),
                    ].join('\n'),
                    code: fault.code,
                  ),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const LocalizedText('Diagnostic details'),
                      content: SingleChildScrollView(
                        child: SelectableText(
                          '${fault.localizedMetadataText}\nStatus: ${snapshot.statusFor(fault.code).map((s) => s.name).join(', ')}',
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const LocalizedText('Close'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
