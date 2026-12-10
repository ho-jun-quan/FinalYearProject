import 'package:flutter/material.dart';

/// Presentation only: stored scans, notification bodies and workshop data keep
/// their original metadata. Also handles notifications saved by older versions.
String dtcSummaryText(String text, {bool critical = false}) {
  final lines = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (RegExp(
      r'^(Status(?:es read)?|Source):',
      caseSensitive: false,
    ).hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^Driving recommendation:',
      caseSensitive: false,
    ).hasMatch(line)) {
      final advice = line.substring(line.indexOf(':') + 1).trim();
      // Unknown-fault warnings are safety information, even in legacy records
      // that put them in the driving-recommendation field.
      if (advice.startsWith('Unknown fault:') ||
          (critical &&
              RegExp(r'\bstop\b', caseSensitive: false).hasMatch(advice))) {
        lines.add(advice);
      }
      continue;
    }
    if (line.isEmpty && (lines.isEmpty || lines.last.isEmpty)) continue;
    lines.add(raw.trimRight());
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

String dtcSummaryTitle(String title) => title.replaceFirst(
  RegExp(r'^(Critical fault warning) \([^)]*\)$'),
  'Critical fault warning',
);

Color dtcSeverityColor(String text, {bool critical = false}) {
  if (critical || RegExp(r'Severity: (Critical|High)\b').hasMatch(text)) {
    return Colors.red;
  }
  if (text.contains('Severity: Medium')) return Colors.orange;
  if (text.contains('Severity: Low')) return Colors.blue;
  return Colors.grey;
}
