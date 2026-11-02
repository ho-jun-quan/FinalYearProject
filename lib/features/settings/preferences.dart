import '../../core/storage/record_store.dart';

class AppPreferences {
  const AppPreferences({
    this.theme = 'system',
    this.accentValue = 0xffc62828,
    this.notifications = true,
    this.language = 'en',
  });
  final String theme;
  final int accentValue;
  final bool notifications;
  final String language;
  AppPreferences copyWith({
    String? theme,
    int? accentValue,
    bool? notifications,
    String? language,
  }) => AppPreferences(
    theme: theme ?? this.theme,
    accentValue: accentValue ?? this.accentValue,
    notifications: notifications ?? this.notifications,
    language: language ?? this.language,
  );
  Map<String, Object?> toJson() => {
    'theme': theme,
    'accentValue': accentValue,
    'notifications': notifications,
    'language': language,
  };
  factory AppPreferences.fromJson(Map<String, Object?> json) => AppPreferences(
    theme: json['theme'] as String? ?? 'system',
    accentValue: (json['accentValue'] as num?)?.toInt() ?? 0xffc62828,
    notifications: json['notifications'] as bool? ?? true,
    language: json['language'] as String? ?? 'en',
  );
}

abstract interface class PreferencesRepository {
  Future<AppPreferences> load(int ownerId);
  Future<void> save(int ownerId, AppPreferences preferences);
}

class LocalPreferencesRepository implements PreferencesRepository {
  LocalPreferencesRepository(this.store);
  final RecordStore store;
  @override
  Future<AppPreferences> load(int ownerId) async {
    final rows = await store.list(ownerId, 'preferences');
    return rows.isEmpty
        ? const AppPreferences()
        : AppPreferences.fromJson(rows.first);
  }

  @override
  Future<void> save(int ownerId, AppPreferences preferences) async {
    if (!const ['light', 'dark', 'system'].contains(preferences.theme) ||
        preferences.language.trim().isEmpty ||
        preferences.accentValue < 0 ||
        preferences.accentValue > 0xffffffff) {
      throw ArgumentError('Choose a valid theme, accent colour and language.');
    }
    await store.put(
      ownerId,
      'preferences',
      'preferences',
      preferences.toJson(),
    );
  }
}
