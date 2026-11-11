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
    this.recordedAt,
    this.recordedRpmAvailable = false,
    this.isRecordedReplay = false,
    this.usedOfflineExplanation = false,
    this.degraded = true,
    this.action,
    this.severity,
    this.failureCode,
  });
  final HealthState state;
  final String message;
  final int sampleCount;
  final int? mileage;
  final String? modelId;
  final DateTime? generatedAt;
  final List<String> findings;
  final DateTime? recordedAt;
  final bool recordedRpmAvailable;
  final bool isRecordedReplay;
  final bool usedOfflineExplanation;
  final bool degraded;
  final String? action;
  final String? severity;
  final String? failureCode;
}

/// Optional scoped inference and lifecycle support; basic repository fakes stay
/// compatible with the original HealthModel interface.
abstract interface class ScopedHealthModel implements HealthModel {
  Future<HealthAssessment> assessWithContext({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    bool urgentWarning = false,
  });
  Future<HealthAssessment> explainRecordedRpm({
    required List<TelemetrySample> telemetry,
    required List<FaultSnapshot> faults,
    int? mileage,
    bool urgentWarning = false,
  });
  Future<void> cancel();
  Future<void> unload();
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
  int _requestGeneration = 0;
  Future<HealthAssessment> evaluate(
    int ownerId,
    String vehicleId, {
    int? mileage,
    bool urgentWarning = false,
  }) async {
    final request = ++_requestGeneration;
    if (mileage != null && mileage < 0) {
      throw ArgumentError.value(mileage, 'mileage');
    }
    final values = await telemetry.samples(ownerId, vehicleId);
    final faults = await telemetry.faultHistory(ownerId, vehicleId);
    if (request != _requestGeneration) {
      throw StateError('Explanation request cancelled');
    }
    if (model.configured &&
        values.isEmpty &&
        faults.isEmpty &&
        !urgentWarning) {
      return HealthAssessment(
        state: HealthState.noTelemetry,
        message:
            'No successful ECU telemetry has been recorded for this vehicle.',
        sampleCount: 0,
        mileage: mileage,
      );
    }
    final scoped = model;
    if (scoped is ScopedHealthModel) {
      return scoped.assessWithContext(
        telemetry: values,
        faults: faults,
        mileage: mileage,
        urgentWarning: urgentWarning,
      );
    }
    return model.assess(telemetry: values, faults: faults, mileage: mileage);
  }

  Future<HealthAssessment> explainRecordedRpm(
    int ownerId,
    String vehicleId, {
    int? mileage,
    bool urgentWarning = false,
  }) async {
    final request = ++_requestGeneration;
    if (mileage != null && mileage < 0) {
      throw ArgumentError.value(mileage, 'mileage');
    }
    final scoped = model;
    if (scoped is! ScopedHealthModel) {
      return evaluate(
        ownerId,
        vehicleId,
        mileage: mileage,
        urgentWarning: urgentWarning,
      );
    }
    final values = await telemetry.samples(ownerId, vehicleId);
    final faults = await telemetry.faultHistory(ownerId, vehicleId);
    if (request != _requestGeneration) {
      throw StateError('Explanation request cancelled');
    }
    return scoped.explainRecordedRpm(
      telemetry: values,
      faults: faults,
      mileage: mileage,
      urgentWarning: urgentWarning,
    );
  }

  Future<void> cancel() async {
    _requestGeneration++;
    final scoped = model;
    if (scoped is ScopedHealthModel) await scoped.cancel();
  }

  Future<void> unload() async {
    _requestGeneration++;
    final scoped = model;
    if (scoped is ScopedHealthModel) await scoped.unload();
  }
}
