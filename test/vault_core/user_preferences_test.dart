import 'package:flutter_test/flutter_test.dart';

import 'package:emblem_vault_mobile/vault_core/user_preferences.dart';

void main() {
  test('defaults to Vietnamese light and round-trips preferences', () {
    const defaults = UserPreferences();
    expect(defaults.languageCode, 'vi');
    expect(defaults.themeMode, 'light');

    final restored = UserPreferences.fromJsonString(
      const UserPreferences(
        languageCode: 'en',
        themeMode: 'dark',
      ).toJsonString(),
    );
    expect(restored.languageCode, 'en');
    expect(restored.themeMode, 'dark');
    expect(restored.searchPasswords, isTrue);
    expect(restored.searchFavoritesOnly, isFalse);
  });

  test('normalizes unsupported preference values safely', () {
    final normalized = UserPreferences(
      languageCode: 'fr',
      themeMode: 'sepia',
    ).normalized();
    expect(normalized.languageCode, 'vi');
    expect(normalized.themeMode, 'light');
  });

  test('persists advanced security preference', () {
    final restored = UserPreferences.fromJsonString(
      const UserPreferences(advancedSecurityEnabled: true).toJsonString(),
    );
    expect(restored.advancedSecurityEnabled, isTrue);
  });

  test('persists advanced search preferences', () {
    final restored = UserPreferences.fromJsonString(
      const UserPreferences(
        searchPasswords: false,
        searchAttachments: true,
        searchContent: false,
        searchNotes: false,
        searchFavoritesOnly: true,
      ).toJsonString(),
    );
    expect(restored.searchPasswords, isFalse);
    expect(restored.searchAttachments, isTrue);
    expect(restored.searchContent, isFalse);
    expect(restored.searchNotes, isFalse);
    expect(restored.searchFavoritesOnly, isTrue);
  });
}
