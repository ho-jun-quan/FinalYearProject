import 'connection_profile.dart';
import 'elm_channel.dart';
import 'obd_failure.dart';
import 'obd_session.dart';

class DiagnosticAttempt {
  const DiagnosticAttempt(this.profile, {this.failure});
  final ConnectionProfile profile;
  final ObdFailure? failure;
  bool get succeeded => failure == null;
}

/// A single bounded auto attempt, then one explicitly experimental generic
/// KWP fast-init trial. It never guesses Proton-specific commands or headers.
class EcuConnectionDiagnostics {
  EcuConnectionDiagnostics(
    this.channel,
    this.session, {
    this.overallBudget = const Duration(seconds: 60),
    this.automaticTimeout = const Duration(seconds: 30),
    this.trialTimeout = const Duration(seconds: 15),
  });

  final ElmChannel channel;
  final ObdSession session;
  final Duration overallBudget;
  final Duration automaticTimeout;
  final Duration trialTimeout;
  final List<DiagnosticAttempt> attempts = [];
  ConnectionProfile? selectedProfile;
  bool _running = false;

  Future<void> run({bool includeKwpTrial = true}) async {
    if (_running) {
      throw const ObdFailure(
        'ECU diagnostics are already running.',
        reason: ObdFailureReason.commandRejected,
        stage: ObdStage.diagnostics,
      );
    }
    if (overallBudget <= Duration.zero) {
      throw const ObdFailure(
        'ECU diagnostic budget expired. Start a fresh connection.',
        reason: ObdFailureReason.budgetExceeded,
        stage: ObdStage.diagnostics,
      );
    }
    _running = true;
    attempts.clear();
    selectedProfile = null;
    try {
      await _run(includeKwpTrial).timeout(
        overallBudget,
        onTimeout: () {
          channel.cancel();
          session.ecuVerified = false;
          throw const ObdFailure(
            'ECU diagnostics reached the total time limit. Check ignition/adapter compatibility and reconnect.',
            reason: ObdFailureReason.budgetExceeded,
            stage: ObdStage.diagnostics,
          );
        },
      );
    } finally {
      _running = false;
    }
  }

  Future<void> _run(bool includeKwpTrial) async {
    await session.initializeAdapter();
    ObdFailure? lastFailure;
    final profiles = [
      ConnectionProfile.genericAutomatic,
      if (includeKwpTrial) ConnectionProfile.kwpFastInitTrial,
    ];
    for (final profile in profiles) {
      try {
        await session.discoverEcu(
          protocol: profile.protocol,
          timeout: profile == ConnectionProfile.genericAutomatic
              ? automaticTimeout
              : trialTimeout,
        );
      } on ObdFailure catch (failure) {
        attempts.add(DiagnosticAttempt(profile, failure: failure));
        lastFailure = failure;
        if (!_canTryAnother(failure)) rethrow;
        continue;
      }
      attempts.add(DiagnosticAttempt(profile));
      selectedProfile = profile;
      await session.refreshMetadata();
      return;
    }
    // Complete terminal replies leave a synchronized channel for metadata.
    // A metadata timeout still poisons it and requires a fresh socket.
    if (channel.valid && channel.transport.connected) {
      try {
        await session.refreshMetadata();
      } on ObdFailure {
        // Optional metadata records its limitation; preserve the ECU probe's
        // original terminal failure as the primary diagnostic result.
      }
    }
    final failure = lastFailure!;
    throw ObdFailure(
      '${includeKwpTrial ? 'Automatic and KWP fast-init trial' : 'Automatic discovery'} failed. '
      'Check ignition and compare a verified Proton-capable reader. '
      '${ConnectionProfile.enhancedProtonLimitation} Last result: ${failure.message}',
      reason: failure.reason,
      stage: failure.stage,
      command: failure.command,
      rawResponse: failure.rawResponse,
      elapsed: failure.elapsed,
    );
  }

  bool _canTryAnother(ObdFailure failure) =>
      channel.valid &&
      channel.transport.connected &&
      failure.stage == ObdStage.ecuDiscovery &&
      const {
        ObdFailureReason.ecuDiscoveryFailed,
        ObdFailureReason.busInitializationFailed,
        ObdFailureReason.noData,
      }.contains(failure.reason);
}
