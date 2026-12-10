import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../bluetooth/transport.dart';
import '../models/obd_vehicle_profile.dart';
import '../models/protocol_selection_store.dart';
import '../models/vehicle_protocol_catalog.dart';
import '../models/vehicle_protocol_option.dart';
import '../obd/obd_failure.dart';
import '../obd/obd_session.dart';
import '../services/obd/ems700_protocol.dart';
import 'debug_controller.dart';
import 'protocol_selector.dart';

class Dashboard extends StatefulWidget {
  const Dashboard({super.key, required this.transport});
  final ScannerTransport transport;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> with WidgetsBindingObserver {
  late final DebugController controller;
  final _selectionStore = ProtocolSelectionStore();
  bool _restoringProfile = true;
  String? _selectionStoreError;
  @override
  void initState() {
    super.initState();
    controller = DebugController(widget.transport);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreProtocol());
  }

  Future<void> _restoreProtocol() async {
    try {
      final id = await _selectionStore.read();
      if (!mounted) return;
      await controller.selectProtocolOption(
        VehicleProtocolCatalog.selectionForId(id),
        reconnect: false,
      );
    } catch (_) {
      if (mounted) {
        _selectionStoreError = 'Could not restore the saved profile.';
      }
    } finally {
      if (mounted) setState(() => _restoringProfile = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(controller.disconnect(preserveError: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  String _time(DateTime? time) => time == null
      ? '—'
      : time.toLocal().toIso8601String().replaceFirst('T', ' ');

  Widget _reading(String title, ObdReading? reading) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(
            reading == null
                ? 'Waiting for ECU'
                : reading.unsupported
                ? 'Unsupported PID'
                : reading.supportUnknown
                ? 'PID support unknown'
                : reading.error != null
                ? 'Unavailable'
                : '${reading.value!.toStringAsFixed(1)} ${reading.unit}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          Text('Updated: ${_time(reading?.timestamp)}'),
          if (reading?.error != null)
            Text(
              reading!.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
  );

  Future<void> _copyTranscript() async {
    final copied = await controller.copyTranscript();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          copied
              ? 'Diagnostic transcript copied.'
              : controller.copyError ?? 'Could not copy transcript.',
        ),
      ),
    );
  }

  Future<void> _chooseProtocol() async {
    if (_restoringProfile || !controller.canSelectProfile) return;
    final option = await Navigator.of(context).push<VehicleProtocolOption>(
      MaterialPageRoute(
        builder: (_) => VehicleProtocolSelector(
          options: VehicleProtocolCatalog.values,
          selectedId: controller.selectedProtocolOption?.id,
        ),
      ),
    );
    if (!mounted || option == null || !controller.canSelectProfile) return;
    setState(() => _restoringProfile = true);
    try {
      await _selectionStore.write(option.id);
      if (mounted) setState(() => _selectionStoreError = null);
    } catch (_) {
      if (mounted) {
        setState(
          () => _selectionStoreError =
              'Profile selected, but could not save it for next launch.',
        );
      }
    } finally {
      if (mounted) setState(() => _restoringProfile = false);
    }
    if (mounted && controller.canSelectProfile) {
      await controller.selectProtocolOption(option);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final c = controller;
      final evidencePrefix = c.bluetoothConnected ? '' : 'Last attempt — ';
      final failure = c.lastFailure;
      return Scaffold(
        appBar: AppBar(title: const Text('CarCare • OBD debug')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'SC02-M04 • Classic SPP',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const LocalizedText(
              'Use while parked with ignition ON. Close other OBD apps before connecting.',
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      key: const ValueKey('obd-protocol-selector'),
                      contentPadding: EdgeInsets.zero,
                      title: const LocalizedText('OBD2 connection profile'),
                      subtitle: Text(
                        c.selectedProtocolOption == null
                            ? c.selectedProfile.label
                            : '${c.selectedProtocolOption!.brand} / '
                                  '${c.selectedProtocolOption!.name}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      enabled: !_restoringProfile && c.canSelectProfile,
                      onTap: !_restoringProfile && c.canSelectProfile
                          ? _chooseProtocol
                          : null,
                    ),
                    if (_selectionStoreError != null)
                      Text(_selectionStoreError!),
                    if (c.selectedProtocolOption != null)
                      Text(c.selectedProtocolOption!.availability),
                    if (!c.canSelectProfile)
                      const LocalizedText('Disconnect before changing the profile.'),
                    const SizedBox(height: 12),
                    Text(
                      c.selected?.name ?? 'No scanner selected',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    if (c.selected != null) Text(c.selected!.address),
                    Text('Connection: ${c.state}'),
                    if (c.attemptProfile != null)
                      Text(
                        '${evidencePrefix}Connection profile: '
                        '${c.attemptConnectionLabel}',
                      ),
                    Text(
                      'Bluetooth: ${c.bluetoothConnected ? 'Connected (RFCOMM SPP)' : 'Disconnected'}',
                    ),
                    Text(
                      '${evidencePrefix}ELM327 communication: ${c.elmVerified ? 'Verified (compatible ATI / AT replies)' : 'Not verified'}',
                    ),
                    Text(
                      '${evidencePrefix}ECU communication: ${c.ecuVerified ? 'Verified by matching ECU response' : 'Not verified / unavailable'}',
                    ),
                    if (c.bluetoothConnected &&
                        !c.ecuVerified &&
                        c.ecuEvidenceObserved)
                      const LocalizedText(
                        'A matching ECU reply was observed earlier in this attempt; latest communication failed.',
                      ),
                    Text('${evidencePrefix}Vehicle protocol: ${c.protocol}'),
                    if (c.protocolDescription != null)
                      Text(
                        'Adapter protocol description: ${c.protocolDescription}',
                      ),
                    if (c.adapterVoltage != null)
                      Text(
                        'Adapter voltage: ${c.adapterVoltage} (does not verify ignition or ECU wiring)',
                      ),
                    if (c.metadataErrors.isNotEmpty)
                      const LocalizedText(
                        'Some optional adapter metadata is unavailable; see transcript.',
                      ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed:
                              _restoringProfile ||
                                  c.busy ||
                                  c.bluetoothConnected
                              ? null
                              : c.scan,
                          icon: const Icon(Icons.bluetooth_searching),
                          label: Text(c.scanning ? 'Scanning…' : 'Scan / list'),
                        ),
                        OutlinedButton(
                          onPressed:
                              c.selected == null ||
                                  _restoringProfile ||
                                  c.busy ||
                                  c.ready ||
                                  !c.canConnectProfile
                              ? null
                              : () => c.connect(c.selected!),
                          child: const LocalizedText('Reconnect'),
                        ),
                        OutlinedButton(
                          onPressed:
                              c.state == 'Disconnected' ||
                                  c.state == 'Disconnecting'
                              ? null
                              : c.disconnect,
                          child: Text(
                            c.diagnosing
                                ? 'Cancel diagnostics'
                                : c.busy && !c.ready && !c.scanning
                                ? 'Cancel connection'
                                : 'Disconnect',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Connection profile: ${c.selectedConnectionLabel}',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      c.isExplicitObdProtocolAttempt
                          ? 'One bounded attempt of the selected ELM protocol is used. '
                                'Protocol 0 enables automatic protocol search; fixed protocol attempts do not switch silently.'
                          : c.selectedProfile.profile ==
                                VehicleProfile.genericAuto
                          ? 'ECU diagnostics retries generic OBD once, then may try experimental KWP fast-init. '
                                'This candidate uses standard requests and requires a matching ECU reply. '
                                'Allow up to 60 seconds; Cancel closes the connection.'
                          : c.isEms700
                          ? 'EMS700 uses KWP fast initialization and its own sensor requests. '
                                'A matching engine-speed reply verifies the ECU. Disconnect before changing profiles.'
                          : 'Connect and ECU diagnostics use the selected vehicle profile. '
                                'A matching Mode 01 response verifies ECU communication. '
                                'Cancel closes the connection. Disconnect before changing profiles.',
                    ),
                    if (c.kwpTrialAttempted)
                      Text(
                        c.ready
                            ? 'KWP fast-init trial: generic Mode 01 verified.'
                            : 'KWP fast-init trial attempted; ECU success not established.',
                      ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: c.canRunDiagnostics
                          ? c.runEcuDiagnostics
                          : null,
                      icon: const Icon(Icons.troubleshoot),
                      label: const LocalizedText('Run ECU diagnostics'),
                    ),
                  ],
                ),
              ),
            ),
            if (c.busy) const LinearProgressIndicator(),
            if (c.error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.error!),
                      if (failure != null) ...[
                        Text('Failed stage: ${failure.stage.label}'),
                        if (failure.command != null)
                          Text('Command: ${failure.command}'),
                        if (failure.elapsed != null)
                          Text(
                            'Elapsed: ${(failure.elapsed!.inMicroseconds / 1000000).toStringAsFixed(2)} s',
                          ),
                        const LocalizedText(
                          'Full reply is retained in the diagnostic transcript.',
                        ),
                      ],
                      TextButton(
                        onPressed: c.settings,
                        child: const LocalizedText('App permission settings'),
                      ),
                    ],
                  ),
                ),
              ),
            if (!c.ready)
              ...c.devices.map(
                (d) => Card(
                  child: ListTile(
                    title: Text(d.name),
                    subtitle: Text(
                      '${d.address}\n${d.paired ? 'Paired' : 'Pair in Android Settings first'} • ${d.bleOnly
                          ? 'BLE only — incompatible'
                          : d.sppAdvertised
                          ? 'SPP advertised'
                          : 'SPP unverified'}',
                    ),
                    isThreeLine: true,
                    trailing: IconButton(
                      icon: const Icon(Icons.link),
                      tooltip: CarCareLocale.text('Connect'),
                      onPressed:
                          _restoringProfile || c.busy || !c.canConnectProfile
                          ? null
                          : () => c.connect(d),
                    ),
                  ),
                ),
              ),
            _reading(
              c.isEms700 ? 'Engine RPM • EMS700' : 'Engine RPM • Mode 01 / 0C',
              c.rpm,
            ),
            _reading(
              c.isEms700
                  ? 'Vehicle speed • EMS700'
                  : 'Vehicle speed • Mode 01 / 0D',
              c.speed,
            ),
            if (c.isEms700) ...[
              const LocalizedText(
                'Fuel level is not defined by the recovered EMS700 profile.',
              ),
              ExpansionTile(
                title: Text('EMS700 sensors (${ems700Sensors.length})'),
                children: [
                  for (final sensor in ems700Sensors)
                    ListTile(
                      title: Text(sensor.name),
                      subtitle: Text(
                        c.ems700Readings[sensor.id]?.error ??
                            (c.ems700Readings[sensor.id]?.value == null
                                ? 'Not read'
                                : '${c.ems700Readings[sensor.id]!.value!.toStringAsFixed(3)} ${sensor.unit}'),
                      ),
                      trailing: IconButton(
                        tooltip: 'Read ${sensor.name}',
                        icon: const Icon(Icons.refresh),
                        onPressed: c.ready && !c.busy
                            ? () => c.readEms700Sensor(sensor.id)
                            : null,
                      ),
                    ),
                ],
              ),
            ] else
              _reading('Fuel level • Mode 01 / 2F', c.fuel),
            if (c.fuelSupportError != null)
              Text(
                'Fuel capability unknown: ${c.fuelSupportError}. Working RPM remains available.',
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FilledButton.tonal(
                      onPressed: c.ready && c.dtcAvailable && !c.busy
                          ? c.retrieveDtcs
                          : null,
                      child: const LocalizedText('Retrieve DTCs'),
                    ),
                    Text(
                      c.isEms700
                          ? 'KWP Mode 18 • ECU trouble codes; never clears codes'
                          : 'Mode 03 • stored emission-related codes; never clears codes',
                    ),
                    if (c.dtcLimitation != null)
                      Text('DTC reading unavailable: ${c.dtcLimitation}'),
                    const SizedBox(height: 8),
                    Text(
                      c.dtcError ??
                          (c.dtcs == null
                              ? 'Not retrieved'
                              : c.dtcs!.isEmpty
                              ? 'No DTCs'
                              : c.dtcs!.join('\n')),
                    ),
                    if (c.dtcTime != null)
                      Text('Retrieved: ${_time(c.dtcTime)}'),
                  ],
                ),
              ),
            ),
            ExpansionTile(
              title: Text('Connection logs (${c.logs.length})'),
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    c.logs.isEmpty ? 'No activity yet.' : c.logs.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            OutlinedButton.icon(
              onPressed: c.records.isEmpty && c.logs.isEmpty
                  ? null
                  : _copyTranscript,
              icon: const Icon(Icons.copy),
              label: const LocalizedText('Copy diagnostic transcript'),
            ),
            ExpansionTile(
              title: Text('Full transcript (${c.records.length} commands)'),
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    c.transcript,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
