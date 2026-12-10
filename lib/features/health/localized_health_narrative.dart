import '../../l10n/locale_controller.dart';
import '../diagnostics/dtc_catalog.dart';
import 'health_narrative.dart';

/// The trained RPM model stays English-only. For the structured host analysis,
/// render the same recorded facts using reviewed, bundled Malay messages.
/// Original English narratives and model outputs are never overwritten.
String localizedHealthNarrative(HealthNarrativeFacts facts) {
  if (CarCareLocale.locale.languageCode != 'ms') {
    return HealthNarrative.render(facts);
  }
  final l = CarCareLocale.messages;
  final paragraphs = <String>[];
  void sentence(String english) => paragraphs.add(CarCareLocale.text(english));
  if (facts.urgent) {
    sentence(
      'Monitoring reported a serious warning. Stop in a safe place and seek qualified assistance. Follow the vehicle warning instructions.',
    );
  }
  final codes = facts.codes.where(DtcCatalog.isValidCode).toSet();
  for (final code in codes.take(2)) {
    final d = DtcCatalog.lookup(code);
    paragraphs.add(l.healthDtc(code, d.localizedDescription));
  }
  if (codes.length > 2) {
    sentence('More codes are available in the recorded details.');
  }
  paragraphs.add(
    facts.rpm.usable
        ? l.healthRpm(HealthNarrative.number(facts.rpm.value!))
        : l.healthMissingRpm,
  );
  paragraphs.add(
    facts.fuel.usable
        ? l.healthFuel(HealthNarrative.number(facts.fuel.value!))
        : l.healthMissingFuel,
  );
  if (facts.mileage != null) {
    paragraphs.add(
      l.healthMileage(
        HealthNarrative.number(facts.mileage!),
        facts.estimatedMileage ? l.healthEstimated : l.healthManual,
      ),
    );
  }
  sentence(
    'These readings alone do not establish whether the vehicle is healthy.',
  );
  if (facts.rpm.state == 'stale' || facts.fuel.state == 'stale') {
    sentence('Some readings are old; they do not describe the vehicle now.');
  }
  if (facts.manualInput) {
    sentence(
      'This is an explanation of manually supplied data, not a live scanner assessment.',
    );
    if ((facts.rpm.usable && facts.rpm.recordedAt == null) ||
        (facts.fuel.usable && facts.fuel.recordedAt == null)) {
      sentence('Reading timestamps were not supplied.');
    }
  }
  if (codes.isEmpty) {
    sentence(
      facts.scanMissing
          ? 'A DTC scan is missing, so faults cannot be ruled out.'
          : 'A scan without reported codes does not rule out a fault.',
    );
  }
  if (!facts.urgent) {
    if (codes.any((code) => DtcCatalog.lookup(code).severe)) {
      sentence(
        'A qualified mechanic should promptly confirm the reported condition. If a serious warning is showing now, stop safely and seek assistance.',
      );
    } else if (codes.isNotEmpty) {
      paragraphs.add(l.healthInvestigate);
    } else {
      sentence(
        'Follow the vehicle service schedule. If you notice symptoms or a warning light, ask a qualified mechanic to assess the vehicle.',
      );
    }
  }
  if (facts.maintenanceDue) {
    sentence(
      'Your saved schedule includes maintenance that is due or approaching its threshold. Confirm the service history with your service provider.',
    );
  }
  return paragraphs.join('\n\n');
}
