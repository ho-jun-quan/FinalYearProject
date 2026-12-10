import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import '../../models/vehicle_protocol_catalog.dart';
import '../../models/vehicle_protocol_option.dart';
import '../../obd/obd_session.dart';
import '../../ui/protocol_selector.dart';
import '../vehicles/vehicle_screens.dart';
import 'diagnostics_monitor.dart';

class DiagnosticScreen extends StatelessWidget {
  const DiagnosticScreen({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final monitor = app.diagnostics, controller = monitor.controller;
    return Scaffold(
      appBar: AppBar(title: const LocalizedText('Live Vehicle Telemetry')),
      body: ContentList(
        children: [
          _DiagnosticSection(
            listenable: app,
            select: () => (
              app.selectedVehicle?.id,
              app.selectedVehicle?.displayName,
              app.selectedVehicle?.scannerName,
              app.selectedVehicle?.scannerAddress,
              controller.state,
              controller.ready,
              controller.busy,
              monitor.error,
              controller.devices,
              controller.selectedProtocolOption,
              controller.selectedProfile,
              controller.canSelectProfile,
              monitor.backgroundEnabled,
            ),
            builder: (context) {
              final vehicle = app.selectedVehicle;
              if (vehicle == null) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  if (controller.busy && !controller.ready)
                    const LinearProgressIndicator(),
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
                      child: const LocalizedText('Forget scanner for this vehicle'),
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
                                  if (context.mounted) {
                                    showError(context, error);
                                  }
                                }
                              },
                      ),
                    ),
                  ListTile(
                    title: const LocalizedText('Connection profile'),
                    subtitle: Text(
                      controller.selectedProtocolOption?.name ??
                          controller.selectedProfile.label,
                    ),
                    trailing: const Icon(Icons.tune),
                    onTap:
                        controller.canSelectProfile &&
                            !monitor.backgroundEnabled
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
                                if (selected == null ||
                                    selected.id != vehicle.id) {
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
                ],
              );
            },
          ),
          const SectionTitle('Real ECU readings'),
          _ReadingTile(
            'Engine speed',
            monitor: monitor,
            reading: () => controller.rpm,
          ),
          _ReadingTile(
            'Fuel level',
            monitor: monitor,
            reading: () => controller.fuel,
          ),
          _ReadingTile(
            'Vehicle speed',
            monitor: monitor,
            reading: () => controller.speed,
          ),
          _DiagnosticSection(
            listenable: app,
            select: () => (
              app.selectedVehicle?.estimatedOdometerKm,
              app.selectedVehicle?.mileageEstimated,
            ),
            builder: (context) {
              final vehicle = app.selectedVehicle;
              if (vehicle == null) return const SizedBox.shrink();
              return Text(
                'Odometer: ${vehicle.estimatedOdometerKm.toStringAsFixed(1)} km (${vehicle.mileageEstimated ? 'estimated from speed' : 'manual reading'})',
              );
            },
          ),
          const MessageCard(
            'When an ECU odometer is unavailable, CarCare estimates distance from fresh ECU speed readings while monitoring. Travel during a disconnection is not counted. Correct the estimate from your dashboard as needed.',
          ),
          OutlinedButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => OdometerCorrectionScreen(
                  app: app,
                  vehicle: app.selectedVehicle!,
                ),
              ),
            ),
            child: const LocalizedText('Correct odometer'),
          ),
        ],
      ),
    );
  }
}

class _ReadingTile extends StatelessWidget {
  const _ReadingTile(
    this.label, {
    required this.monitor,
    required this.reading,
  });
  final String label;
  final DiagnosticsMonitor monitor;
  final ObdReading? Function() reading;
  @override
  Widget build(BuildContext context) => _DiagnosticSection(
    listenable: monitor,
    select: () => (monitor.controller.ready, reading()),
    builder: (context) {
      final value = reading();
      final text = !monitor.controller.ready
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
    },
  );
}

/// Rebuild a section only when the diagnostic values it displays change.
class _DiagnosticSection<T> extends StatefulWidget {
  const _DiagnosticSection({
    required this.listenable,
    required this.select,
    required this.builder,
  });

  final Listenable listenable;
  final T Function() select;
  final WidgetBuilder builder;

  @override
  State<_DiagnosticSection<T>> createState() => _DiagnosticSectionState<T>();
}

class _DiagnosticSectionState<T> extends State<_DiagnosticSection<T>> {
  late T _value;

  @override
  void initState() {
    super.initState();
    _value = widget.select();
    widget.listenable.addListener(_changed);
  }

  void _changed() {
    final value = widget.select();
    if (value != _value) setState(() => _value = value);
  }

  @override
  void didUpdateWidget(covariant _DiagnosticSection<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_changed);
      widget.listenable.addListener(_changed);
    }
    _value = widget.select();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
