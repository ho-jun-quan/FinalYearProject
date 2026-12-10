import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/widgets/common.dart';
import 'vehicles.dart';

class VehicleListScreen extends StatelessWidget {
  const VehicleListScreen({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const LocalizedText('My vehicles')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => VehicleFormScreen(app: app)),
        ),
        icon: const Icon(Icons.add),
        label: const LocalizedText('Add vehicle'),
      ),
      body: ContentList(
        children: [
          const MessageCard(
            'Odometer estimates add distance from ECU speed while monitoring. Correct the reading from your dashboard whenever needed. Unmonitored travel is not counted.',
          ),
          if (app.vehicleList.isEmpty)
            const MessageCard(
              'No vehicles yet. Add a vehicle to start tracking its service history.',
              icon: Icons.directions_car_outlined,
            ),
          for (final vehicle in app.vehicleList)
            Card(
              child: ListTile(
                isThreeLine: true,
                leading: const Icon(Icons.directions_car),
                title: Text(vehicle.displayName),
                subtitle: Text(
                  '${vehicle.year} · ${vehicle.estimatedOdometerKm.toStringAsFixed(1)} km (${vehicle.mileageEstimated ? 'estimated' : 'manual'})\nScanner: ${vehicle.scannerName ?? 'not assigned'}',
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        VehicleFormScreen(app: app, vehicle: vehicle),
                  ),
                ),
                trailing: IconButton(
                  tooltip: CarCareLocale.text('Delete vehicle'),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (!await confirmAction(
                      context,
                      'Delete ${vehicle.plate}?',
                      'Delete this vehicle and its local service, diagnostic and booking records?',
                    )) {
                      return;
                    }
                    try {
                      await app.deleteVehicle(vehicle.id);
                    } catch (error) {
                      if (context.mounted) showError(context, error);
                    }
                  },
                ),
              ),
            ),
          const SizedBox(height: 90),
        ],
      ),
    ),
  );
}

class VehicleFormScreen extends StatefulWidget {
  const VehicleFormScreen({super.key, required this.app, this.vehicle});
  final AppController app;
  final Vehicle? vehicle;
  @override
  State<VehicleFormScreen> createState() => _VehicleFormScreenState();
}

class _VehicleFormScreenState extends State<VehicleFormScreen> {
  final form = GlobalKey<FormState>();
  bool _mileageEdited = false;
  late final plate = TextEditingController(text: widget.vehicle?.plate);
  late final make = TextEditingController(text: widget.vehicle?.make);
  late final model = TextEditingController(text: widget.vehicle?.model);
  late final year = TextEditingController(
    text: '${widget.vehicle?.year ?? DateTime.now().year}',
  );
  late final mileage = TextEditingController(
    text: '${widget.vehicle?.mileage ?? 0}',
  );
  @override
  void dispose() {
    for (final controller in [plate, make, model, year, mileage]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.vehicle == null ? 'Add vehicle' : 'Edit vehicle'),
    ),
    body: ContentList(
      children: [
        Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormFieldInput(plate, 'License plate'),
              FormFieldInput(make, 'Make'),
              FormFieldInput(model, 'Model'),
              FormFieldInput(
                year,
                'Model year',
                number: true,
                validator: (value) {
                  final y = int.tryParse(value ?? '');
                  return y == null || y < 1886 || y > DateTime.now().year + 1
                      ? 'Enter a valid model year'
                      : null;
                },
              ),
              FormFieldInput(
                mileage,
                'Current odometer (km)',
                number: true,
                validator: mileageValue,
                onChanged: (_) => _mileageEdited = true,
              ),
              const MessageCard(
                'Enter the dashboard odometer to correct an estimate upwards or downwards. Future measured distance is added to the corrected reading.',
              ),
              AsyncAction(
                label: 'Save vehicle',
                icon: Icons.save_outlined,
                action: () async {
                  if (!form.currentState!.validate()) return;
                  final app = widget.app;
                  final vehicle =
                      widget.vehicle?.copyWith(
                        plate: plate.text,
                        make: make.text,
                        model: model.text,
                        year: int.parse(year.text),
                      ) ??
                      Vehicle.create(
                        ownerId: app.ownerId,
                        plate: plate.text,
                        make: make.text,
                        model: model.text,
                        year: int.parse(year.text),
                        mileage: int.parse(mileage.text),
                      );
                  await app.saveVehicle(
                    vehicle,
                    odometerCorrection: widget.vehicle != null && _mileageEdited
                        ? int.parse(mileage.text)
                        : null,
                  );
                  await app.selectVehicle(vehicle.id);
                  if (context.mounted) Navigator.pop(context);
                },
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class OdometerCorrectionScreen extends StatefulWidget {
  const OdometerCorrectionScreen({
    super.key,
    required this.app,
    required this.vehicle,
  });
  final AppController app;
  final Vehicle vehicle;

  @override
  State<OdometerCorrectionScreen> createState() =>
      _OdometerCorrectionScreenState();
}

class _OdometerCorrectionScreenState extends State<OdometerCorrectionScreen> {
  final form = GlobalKey<FormState>();
  late final mileage = TextEditingController(text: '${widget.vehicle.mileage}');

  @override
  void dispose() {
    mileage.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const LocalizedText('Correct odometer')),
    body: ContentList(
      children: [
        Text(widget.vehicle.displayName),
        Text(
          'Current estimate: ${widget.vehicle.estimatedOdometerKm.toStringAsFixed(1)} km',
        ),
        const MessageCard(
          'Enter the odometer shown on your dashboard. This replaces the app reading, including fractional distance, and recalculates mileage remaining for every maintenance item. Service history stays unchanged.',
        ),
        Form(
          key: form,
          child: FormFieldInput(
            mileage,
            'Actual odometer (km)',
            number: true,
            validator: mileageValue,
          ),
        ),
        AsyncAction(
          label: 'Save odometer correction',
          icon: Icons.save_outlined,
          action: () async {
            if (!form.currentState!.validate()) return;
            await widget.app.correctOdometer(
              widget.vehicle,
              int.parse(mileage.text),
            );
            if (context.mounted) Navigator.pop(context);
          },
        ),
      ],
    ),
  );
}
