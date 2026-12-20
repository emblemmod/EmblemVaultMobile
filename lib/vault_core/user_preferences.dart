import 'dart:convert';

class UserPreferences {
  const UserPreferences({
    this.languageCode = 'vi',
    this.themeMode = 'light',
    this.searchPasswords = true,
    this.searchAttachments = true,
    this.searchContent = true,
    this.searchNotes = true,
    this.searchFavoritesOnly = false,
    this.advancedSecurityEnabled = false,
  });

  final String languageCode;
  final String themeMode;
  final bool searchPasswords;
  final bool searchAttachments;
  final bool searchContent;
  final bool searchNotes;
  final bool searchFavoritesOnly;
  final bool advancedSecurityEnabled;

  UserPreferences normalized() => UserPreferences(
    languageCode: languageCode == 'en' ? 'en' : 'vi',
    themeMode: themeMode == 'dark' ? 'dark' : 'light',
    searchPasswords: searchPasswords,
    searchAttachments: searchAttachments,
    searchContent: searchContent,
    searchNotes: searchNotes,
    searchFavoritesOnly: searchFavoritesOnly,
    advancedSecurityEnabled: advancedSecurityEnabled,
  );

  Map<String, dynamic> toJson() => {
    'languageCode': normalized().languageCode,
    'themeMode': normalized().themeMode,
    'searchPasswords': normalized().searchPasswords,
    'searchAttachments': normalized().searchAttachments,
    'searchContent': normalized().searchContent,
    'searchNotes': normalized().searchNotes,
    'searchFavoritesOnly': normalized().searchFavoritesOnly,
    'advancedSecurityEnabled': normalized().advancedSecurityEnabled,
  };

  String toJsonString() => jsonEncode(toJson());

  factory UserPreferences.fromJson(Map<String, dynamic> json) {
    return UserPreferences(
      languageCode: json['languageCode'] is String
          ? json['languageCode'] as String
          : 'vi',
      themeMode: json['themeMode'] is String
          ? json['themeMode'] as String
          : 'light',
      searchPasswords: json['searchPasswords'] is bool
          ? json['searchPasswords'] as bool
          : true,
      searchAttachments: json['searchAttachments'] is bool
          ? json['searchAttachments'] as bool
          : true,
      searchContent: json['searchContent'] is bool
          ? json['searchContent'] as bool
          : true,
      searchNotes: json['searchNotes'] is bool
          ? json['searchNotes'] as bool
          : true,
      searchFavoritesOnly: json['searchFavoritesOnly'] is bool
          ? json['searchFavoritesOnly'] as bool
          : false,
      advancedSecurityEnabled: json['advancedSecurityEnabled'] is bool
          ? json['advancedSecurityEnabled'] as bool
          : false,
    ).normalized();
  }

  factory UserPreferences.fromJsonString(String value) {
    try {
      final decoded = jsonDecode(value);
      return decoded is Map
          ? UserPreferences.fromJson(Map<String, dynamic>.from(decoded))
          : const UserPreferences();
    } catch (_) {
      return const UserPreferences();
    }
  }
}
