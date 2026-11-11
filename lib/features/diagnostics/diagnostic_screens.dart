import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../../models/vehicle_protocol_catalog.dart';
import '../../models/vehicle_protocol_option.dart';
import '../../obd/obd_session.dart';
import '../../ui/dashboard.dart';
import '../../ui/protocol_selector.dart';
import '../../bluetooth/classic_transport.dart';
import '../vehicles/vehicle_screens.dart';
import 'dtc_catalog.dart';
import 'telemetry_repository.dart';

class DiagnosticScreen extends StatefulWidget {
  const DiagnosticScreen({super.key, required this.app});
  final AppController app;
  @override
  State<DiagnosticScreen> createState() => _DiagnosticScreenState();
}

class _DiagnosticScreenState extends State<DiagnosticScreen> {
  late Future<List<TelemetrySample>> history = _history();
  late Future<FaultSnapshot?> faults = _faults();
  Future<List<TelemetrySample>> _history() => widget.app.telemetry.samples(
    widget.app.ownerId,
    widget.app.selectedVehicle!.id,
    limit: 20,
  );
  Future<FaultSnapshot?> _faults() => widget.app.telemetry.latestFaults(
    widget.app.ownerId,
    widget.app.selectedVehicle!.id,
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app.diagnostics,
    builder: (context, _) {
      final app = widget.app,
          monitor = app.diagnostics,
          controller = monitor.controller;
      final vehicle = app.selectedVehicle!;
      return Scaffold(
        appBar: AppBar(title: const Text('Live Vehicle Telemetry')),
        body: ContentList(
          children: [
            Text(
              vehicle.displayName,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            MessageCard(
              controller.state,
              icon: controller.ready
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth_disabled,
            ),
            if (controller.busy) const LinearProgressIndicator(),
            if (monitor.error != null)
              MessageCard(monitor.error!, icon: Icons.error_outline),
            Text(
              'Saved scanner: ${vehicle.scannerName ?? 'None'}${vehicle.scannerAddress == null ? '' : ' · ${vehicle.scannerAddress}'}',
            ),
            Wrap(
              spacing: 8,
              children: [
                AsyncAction(
                  label: 'Connect / Reconnect',
                  icon: Icons.bluetooth_connected,
                  action: controller.busy ? null : monitor.connectSaved,
                ),
                AsyncAction(
                  label: 'Disconnect',
                  icon: Icons.bluetooth_disabled,
                  action: monitor.disconnect,
                ),
                AsyncAction(
                  label: 'Discover scanners',
                  icon: Icons.search,
                  action: () async {
                    if (!await confirmAction(
                      context,
                      'Allow Bluetooth discovery?',
                      'CarCare will request Nearby Devices permission to discover paired Classic SPP scanners. Only the scanner you select will be connected.',
                    )) {
                      return;
                    }
                    await monitor.scan();
                  },
                ),
              ],
            ),
            if (vehicle.scannerAddress != null)
              TextButton(
                onPressed: () async {
                  await monitor.disconnect();
                  await app.saveVehicle(
                    vehicle.copyWith(clearScanner: true),
                    resumeMonitoring: false,
                  );
                  await app.refresh();
                },
                child: const Text('Forget scanner for this vehicle'),
              ),
            for (final device in controller.devices)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.bluetooth),
                  title: Text(device.name),
                  subtitle: Text(
                    '${device.address} · ${device.paired ? 'paired' : 'pair in Android Bluetooth settings'}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: controller.busy
                      ? null
                      : () async {
                          try {
                            await app.saveVehicle(
                              vehicle.copyWith(
                                scannerAddress: device.address,
                                scannerName: device.name,
                              ),
                              resumeMonitoring: false,
                            );
                            await app.refresh();
                            await monitor.connectDevice(device);
                          } catch (error) {
                            if (context.mounted) showError(context, error);
                          }
                        },
                ),
              ),
            ListTile(
              title: const Text('Connection profile'),
              subtitle: Text(
                controller.selectedProtocolOption?.name ??
                    controller.selectedProfile.label,
              ),
              trailing: const Icon(Icons.tune),
              onTap: controller.canSelectProfile && !monitor.backgroundEnabled
                  ? () async {
                      final option =
                          await Navigator.push<VehicleProtocolOption>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => VehicleProtocolSelector(
                                options: VehicleProtocolCatalog.values,
                                selectedId:
                                    controller.selectedProtocolOption?.id,
                              ),
                            ),
                          );
                      if (option != null) {
                        try {
                          final selected = app.selectedVehicle;
                          if (selected == null || selected.id != vehicle.id) {
                            throw StateError(
                              'The selected vehicle changed. Reopen scanner settings.',
                            );
                          }
                          await app.saveVehicle(
                            selected.copyWith(protocolId: option.id),
                            resumeMonitoring: false,
                          );
                          await controller.selectProtocolOption(
                            option,
                            reconnect: false,
                          );
                          await app.refresh();
                        } catch (error) {
                          if (context.mounted) showError(context, error);
                        }
                      }
                    }
                  : null,
            ),
            const SectionTitle('Monitoring'),
            MessageCard(monitor.monitoringDescription),
            AsyncAction(
              label: monitor.backgroundEnabled
                  ? 'Stop background monitoring'
                  : 'Enable background monitoring',
              icon: Icons.sensors,
              action: () async {
                if (monitor.backgroundEnabled) {
                  await monitor.stopBackground();
                  return;
                }
                if (!await confirmAction(
                  context,
                  'Enable background monitoring?',
                  'Android will show a persistent notification while this selected scanner is monitored. It uses battery and can be stopped in the notification. Closing the task or force-stopping ends monitoring.',
                )) {
                  return;
                }
                await monitor.startBackground();
              },
            ),
            const SectionTitle('Real ECU readings'),
            _ReadingTile(
              'Engine speed',
              controller.rpm,
              connected: controller.ready,
            ),
            _ReadingTile(
              'Fuel level',
              controller.fuel,
              connected: controller.ready,
            ),
            _ReadingTile(
              'Vehicle speed',
              controller.speed,
              connected: controller.ready,
            ),
            Text(
              'Odometer: ${app.selectedVehicle!.estimatedOdometerKm.toStringAsFixed(1)} km (${app.selectedVehicle!.mileageEstimated ? 'estimated from speed' : 'manual reading'})',
            ),
            const MessageCard(
              'When an ECU odometer is unavailable, CarCare estimates distance from fresh ECU speed readings while monitoring. Travel during a disconnection is not counted. Correct the estimate from your dashboard as needed.',
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      OdometerCorrectionScreen(app: app, vehicle: vehicle),
                ),
              ),
              child: const Text('Correct odometer'),
            ),
            const SectionTitle('Diagnostic trouble codes'),
            Text(
              controller.dtcTime == null
                  ? 'No successful scan this connection'
                  : 'Scanned ${dateText(controller.dtcTime!.toLocal())}',
            ),
            if (controller.dtcError != null)
              MessageCard(controller.dtcError!, icon: Icons.error_outline),
            if (controller.dtcLimitation != null)
              MessageCard(controller.dtcLimitation!),
            AsyncAction(
              label: 'Read current fault codes',
              icon: Icons.troubleshoot,
              action:
                  controller.ready &&
                      controller.dtcAvailable &&
                      !controller.busy
                  ? () async {
                      await monitor.retrieveDtcs();
                      if (mounted) {
                        setState(() {
                          faults = _faults();
                          history = _history();
                        });
                      }
                    }
                  : null,
            ),
            if (controller.dtcs != null)
              ..._codeWidgets(controller.dtcs!)
            else
              FutureBuilder<FaultSnapshot?>(
                future: faults,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return MessageCard('${snapshot.error}');
                  }
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const LinearProgressIndicator();
                  }
                  if (snapshot.data == null) {
                    return const MessageCard(
                      'No stored ECU scan. Connect the saved scanner to read real fault data.',
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Last saved scan (not live): ${dateText(snapshot.data!.timestamp.toLocal())}',
                      ),
                      ..._codeWidgets(snapshot.data!.codes),
                    ],
                  );
                },
              ),
            const Text(
              'Code descriptions are a local lookup, not an AI diagnosis. Unknown or manufacturer-specific codes require workshop documentation. Alarms obey Android sound and notification settings.',
            ),
            const SectionTitle('Saved telemetry'),
            AsyncAction(
              label: 'Refresh saved readings',
              icon: Icons.refresh,
              action: () async {
                setState(() => history = _history());
              },
            ),
            FutureBuilder<List<TelemetrySample>>(
              future: history,
              builder: (context, snapshot) {
                if (snapshot.hasError) return MessageCard('${snapshot.error}');
                if (!snapshot.hasData) return const LinearProgressIndicator();
                return Column(
                  children: [
                    if (snapshot.data!.isEmpty)
                      const MessageCard(
                        'No successful telemetry saved. Unsupported values are not recorded.',
                      ),
                    for (final sample in snapshot.data!)
                      ListTile(
                        title: Text(
                          '${sample.metric}: ${sample.value.toStringAsFixed(1)} ${sample.unit}',
                        ),
                        subtitle: Text(dateText(sample.timestamp.toLocal())),
                      ),
                  ],
                );
              },
            ),
            OutlinedButton(
              onPressed: () async {
                await monitor.disconnect();
                if (context.mounted) {
                  await Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => Dashboard(transport: ClassicTransport()),
                    ),
                  );
                }
              },
              child: const Text('Open Task 1 diagnostic console'),
            ),
          ],
        ),
      );
    },
  );
  List<Widget> _codeWidgets(List<String> codes) => [
    if (codes.isEmpty)
      const MessageCard(
        'No DTCs reported by this successful scan. This is not a guarantee of mechanical health.',
      ),
    for (final code in codes)
      FutureBuilder<DtcDefinition>(
        future: widget.app.telemetry.definition(widget.app.ownerId, code),
        builder: (context, snapshot) {
          final definition = snapshot.data ?? DtcCatalog.lookup(code);
          return Card(
            child: ListTile(
              leading: Icon(
                definition.severe ? Icons.warning_amber : Icons.info_outline,
              ),
              title: Text('$code · ${definition.description}'),
              subtitle: Text(
                [
                  definition.advice,
                  if (definition.systemCategory != null)
                    'System: ${definition.systemCategory}',
                  if (definition.defaultTasks.isNotEmpty)
                    'Workshop checks: ${definition.defaultTasks.join('; ')}',
                ].join('\n'),
              ),
            ),
          );
        },
      ),
  ];
}

class _ReadingTile extends StatelessWidget {
  const _ReadingTile(this.label, this.reading, {required this.connected});
  final String label;
  final ObdReading? reading;
  final bool connected;
  @override
  Widget build(BuildContext context) {
    final value = reading;
    final text = !connected
        ? 'Unavailable · scanner not ready'
        : value == null
        ? 'Waiting for ECU reading'
        : value.unsupported
        ? 'Unsupported by this ECU'
        : value.supportUnknown
        ? 'PID support unknown'
        : value.error != null
        ? 'Read failed: ${value.error}'
        : value.value == null
        ? 'No valid value'
        : '${value.value!.toStringAsFixed(1)} ${value.unit}';
    return Card(
      child: ListTile(
        title: Text(label),
        subtitle: Text(text),
        trailing: const Icon(Icons.sensors),
      ),
    );
  }
}
