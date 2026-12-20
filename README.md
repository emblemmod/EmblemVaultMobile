# Emblem Vault Mobile

Emblem Vault Mobile is an Android-first Flutter application for keeping passwords and documents in a local encrypted vault.

The project is designed around a local-first model: vault data is stored on the device, and backup/export is controlled by the user. It does not provide cloud synchronization or server-side account recovery.

The public project repository is [github.com/emblemmod/EmblemVaultMobile](https://github.com/emblemmod/EmblemVaultMobile).

## Current status

This is a beta project. The Android flows have been tested with automated Flutter tests, an Android emulator, and selected Android device checks. It has **not** received an independent security audit. iOS source is included, but a complete iOS build and device validation require macOS and Xcode.

Please review the limitations below before using the application for important data.

## Features

- Local encrypted vault for password items and document attachments.
- Argon2id key derivation and AES-256-GCM authenticated encryption.
- Master-password unlock and optional biometric unlock.
- Optional TOTP two-step verification and recovery codes.
- Automatic locking and explicit manual lock.
- Password search, favorites, editing, and secure temporary clipboard clearing.
- Streaming encrypted attachment import and export with progress and cancellation.
- Basic bounded previews for text, CSV, images, PDF, archives, and selected Office formats.
- EVSN snapshots and optional encrypted transport bundles for backup and migration.
- Vietnamese and English interfaces with light and dark themes.

## Important limitations

- This project is not a replacement for a professionally audited password manager.
- There is no cloud sync or server-side recovery path.
- Losing the master password, required TOTP/recovery material, or an Advanced Security recovery code can make data unrecoverable by design.
- Preview support is bounded and intentionally basic for some formats. Complex Office files, large files, malformed files, and some archive/PDF features may require external applications.
- Native filesystem, picker, lifecycle, memory, and device compatibility behavior can vary across Android versions and manufacturers.
- iOS has not been fully built or validated in the current development environment.

## Requirements

- Flutter SDK compatible with the Dart constraint in [pubspec.yaml](pubspec.yaml).
- Android SDK for Android builds.
- A configured Flutter device or emulator for `flutter run`.

## Update checking

The app checks the public manifest at [`updates.json`](updates.json) through GitHub Raw:

```text
https://raw.githubusercontent.com/emblemmod/EmblemVaultMobile/main/updates.json
```

When publishing a release, update the `emblem-vault-mobile` entry in `updates.json` and create the matching GitHub Release. The manifest should point to the repository's Releases page for both `releaseUrl` and `downloadUrl` unless a separate download page is provided.

## Development

```powershell
flutter pub get
flutter analyze
flutter test
flutter run
```

On Windows, [build.bat](build.bat) provides shortcuts:

```bat
build.bat
build.bat debug
build.bat release
build.bat split
build.bat install
build.bat install-release
build.bat clean
```

After a build, `build.bat clean` (or [clean.bat](clean.bat)) removes Flutter, Gradle, and platform-generated files before review or commit. It preserves source files, Git metadata, release keystores, and `android/key.properties`.

Debug builds do not require a release signing key. Public clones can also run `build.bat release` and `build.bat split` without signing material; these commands produce unsigned release APKs for build verification. To create an installable or distributable signed APK, add a private local keystore and `android/key.properties`. Neither should ever be committed to source control. `build.bat install-release` intentionally requires that signing configuration. See [SECURITY.md](SECURITY.md) for additional guidance.

## Project structure

- `lib/` — Flutter application UI and vault workflows.
- `lib/vault_core/` — encryption, storage, snapshots, attachment transfer, archive inspection, and security services.
- `test/` — unit and widget tests.
- `android/`, `ios/`, `linux/`, `macos/`, `web/`, `windows/` — platform integrations.
- `assets/` — application branding.

## Data and backup

The vault uses an application-owned EVLT format and encrypted EVSN snapshots. These formats are specific to this project and are not direct replacements for unrelated vault or Windows file formats.

Backups and exported bundles should be treated as highly sensitive. Keep the master password, TOTP/recovery material, and any optional ZIP password separate and protected.

## AI-assisted development

AI coding assistance was used during development of this project for code exploration, implementation support, refactoring, test drafting, debugging, and documentation. The maintainer remains responsible for the resulting code and project decisions; generated suggestions were reviewed and validated where practical with the test suite and local builds.

AI assistance is not a security audit or a substitute for expert review. Security-sensitive changes should be independently reviewed before production use.

## Contributing

Bug reports and focused pull requests are welcome. Please describe the platform, Flutter version, reproduction steps, and relevant test results. Do not attach real vaults, passwords, recovery codes, private documents, keystores, or other sensitive material to issues or pull requests.

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE).
