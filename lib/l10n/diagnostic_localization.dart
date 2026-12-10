import '../features/diagnostics/dtc_catalog.dart';
import 'locale_controller.dart';

import 'package:flutter/widgets.dart';

class DiagnosticText extends StatelessWidget {
  const DiagnosticText(this.data, {super.key, this.style, this.code});
  final String data;
  final TextStyle? style;
  final String? code;
  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return Text(localizedDiagnostic(data, code: code), style: style);
  }
}

/// Known structured DTC metadata, including historical notifications. The
/// stored body and its identifiers remain untouched.
String localizedDiagnostic(String original, {String? code}) {
  if (CarCareLocale.locale.languageCode != 'ms') return original;
  var result = original;
  final codes = RegExp(r'\b[PCBU][0-3][0-9A-F]{3}\b')
      .allMatches(original)
      .map((m) => m[0]!)
      .toSet();
  if (code != null) codes.add(code);
  for (final code in codes) {
    final d = DtcCatalog.lookup(code);
    for (final entry in {
      'technicalDescription': d.description,
      'plainEnglishExplanation': d.explanation,
      'affectedSystem': d.systemCategory ?? 'Undetermined',
      'drivingRecommendation': d.advice,
      'severity': d.referenceSeverity,
    }.entries) {
      result = result.replaceAll(
        entry.value,
        DtcCatalog.localizedField(code, entry.key, entry.value),
      );
    }
  }
  for (final label in [
    'System:',
    'Severity:',
    'Driving recommendation:',
    'Air & fuel',
    'Chassis & brakes',
    'Module network',
    'Idle & speed',
    'Computer',
    'Ignition',
    'Injection',
    'Emissions',
    'Transmission',
    'Body',
    'Stop immediately when safe. If stationary, avoid driving.',
    'Critical fault warning',
    'Pending warning:',
  ]) {
    result = result.replaceAll(label, CarCareLocale.text(label));
  }
  return result;
}
