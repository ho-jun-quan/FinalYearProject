import '../diagnostics/telemetry_repository.dart';

enum HealthState { modelNotConfigured, noTelemetry, ready, unavailable }

class HealthAssessment {
  const HealthAssessment({
    required this.state,
    required this.message,
    required this.sampleCount,
    this.mileage,
    this.modelId,
    this.generatedAt,
    this.findings = const [],
  });
  final HealthState state;
  final String message;
  final int sampleCount;
  final int? mileage;
  final String? modelId;
  final DateTime? generatedAt;
  final List<String> findings;
}

/// Task 4 supplies a model with a validated preprocessing contract.
abstract interface class HealthModel {
  String get id;
  bool get configured;
  Future<HealthAssessment> assess({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
  });
}

class UnconfiguredHealthModel implements HealthModel {
  const UnconfiguredHealthModel();
  @override
  String get id => 'unconfigured';
  @override
  bool get configured => false;
  @override
  Future<HealthAssessment> assess({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
  }) async => HealthAssessment(
    state: HealthState.modelNotConfigured,
    message: 'AI model not configured. Real telemetry is stored locally for Task 4; no AI prediction has been generated.',
    sampleCount: telemetry.length,
    mileage: mileage,
  );
}

class HealthRepository {
  HealthRepository(this.telemetry, {HealthModel? model})
    : model = model ?? const UnconfiguredHealthModel();
  final TelemetryDataSource telemetry;
  final HealthModel model;
  Future<HealthAssessment> evaluate(
    int ownerId,
    String vehicleId, {
    int? mileage,
  }) async {
    if (mileage != null && mileage < 0) {
      throw ArgumentError.value(mileage, 'mileage');
    }
    final values = await telemetry.samples(ownerId, vehicleId);
    final faults = await telemetry.faultHistory(ownerId, vehicleId);
    if (model.configured && values.isEmpty) {
      return HealthAssessment(
        state: HealthState.noTelemetry,
        message:
            'No successful ECU telemetry has been recorded for this vehicle.',
        sampleCount: 0,
        mileage: mileage,
      );
    }
    return model.assess(telemetry: values, faults: faults, mileage: mileage);
  }
}
