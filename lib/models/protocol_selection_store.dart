import 'package:flutter/services.dart';

/// Android keeps only the stable selector ID, never a list position or commands.
class ProtocolSelectionStore {
  static const channel = MethodChannel('carcare/protocol_selection');

  Future<String?> read() async {
    try {
      return await channel.invokeMethod<String>('read');
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> write(String id) async {
    try {
      await channel.invokeMethod<void>('write', {'id': id});
    } on MissingPluginException {
      // Widget tests and non-Android previews retain the in-memory selection.
    }
  }
}
