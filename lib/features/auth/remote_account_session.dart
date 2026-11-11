/// Executes a same-project server function without exposing bearer credentials.
abstract interface class RemoteAccountSession {
  int? get currentOwnerId;
  Future<Map<String, Object?>> invokeFunction(
    String functionName,
    String action,
    Map<String, Object?> values, {
    required int ownerId,
  });
}
