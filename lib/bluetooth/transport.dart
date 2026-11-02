import 'dart:typed_data';

class ScannerDevice {
  const ScannerDevice(
    this.address,
    this.name, {
    this.paired = false,
    this.bleOnly = false,
    this.sppAdvertised = false,
  });
  final String address;
  final String name;
  final bool paired;
  final bool bleOnly;
  final bool sppAdvertised;
}

class DebugFailure implements Exception {
  const DebugFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Byte transport only: no ELM commands or Flutter UI dependency.
abstract class ScannerTransport {
  Stream<Uint8List> get input;
  Stream<bool> get connectionChanges;
  bool get connected;
  Future<List<ScannerDevice>> scan();
  Future<void> connect(ScannerDevice device);
  Future<void> write(Uint8List bytes);
  Future<void> disconnect();
  Future<void> openSettings();
  Future<void> dispose();
}
