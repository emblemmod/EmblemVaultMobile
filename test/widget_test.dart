import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as flutter_material;
import 'package:material_ui/material_ui.dart';

import 'package:emblem_vault_mobile/main.dart';
import 'package:emblem_vault_mobile/theme.dart';
import 'package:emblem_vault_mobile/vault_core/auto_lock_policy.dart';
import 'package:emblem_vault_mobile/vault_core/attachment_transfer.dart';
import 'package:emblem_vault_mobile/vault_core/biometric_unlock.dart';
import 'package:emblem_vault_mobile/vault_core/totp_auth.dart';
import 'package:emblem_vault_mobile/vault_core/vault_attachment_store.dart';
import 'package:emblem_vault_mobile/vault_core/vault_controller.dart';
import 'package:emblem_vault_mobile/vault_core/transfer_limits.dart';
import 'package:emblem_vault_mobile/vault_core/vault_core.dart';
import 'package:emblem_vault_mobile/vault_core/vault_file_store.dart';

final fastCore = const VaultCore(
  kdf: VaultKdfParameters(memory: 8, iterations: 1, parallelism: 1),
);

class WidgetSecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

Future<void> openVault(WidgetTester tester) async {
  await tester.pumpWidget(
    EmblemVaultApp(
      storage: MemoryVaultStorage(),
      core: fastCore,
      initialLanguage: AppLanguage.english,
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  await tester.enterText(find.byType(TextField).at(0), '12345678');
  await tester.enterText(find.byType(TextField).at(1), '12345678');
  await tester.tap(find.text('Create'));
  for (var i = 0; i < 20 && find.text('Your vault').evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  expect(find.text('Your vault'), findsOneWidget);
}

void main() {
  test('names snapshots with a readable local timestamp', () {
    expect(
      snapshotFileName(DateTime(2026, 12, 17, 11, 51, 58)),
      'emblem-vault-2026-12-17_11-51-58.evsn',
    );
  });

  testWidgets('shows the TOTP setup dialog above Settings', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final totp = TotpAuthService(store: WidgetSecretStore());
    await tester.pumpWidget(
      EmblemVaultApp(
        storage: MemoryVaultStorage(),
        core: fastCore,
        totp: totp,
        initialLanguage: AppLanguage.english,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField).at(0), '12345678');
    await tester.enterText(find.byType(TextField).at(1), '12345678');
    await tester.tap(find.text('Create'));
    for (var i = 0; i < 20 && find.text('Your vault').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    final totpSwitch = find.ancestor(
      of: find.text('Two-step verification (TOTP)'),
      matching: find.byType(SwitchListTile),
    );
    final totpToggle = find.descendant(
      of: totpSwitch,
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(totpToggle);
    await tester.tap(totpToggle);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Master password'),
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField).last, '12345678');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(find.text('Set up two-step verification'), findsOneWidget);
    expect(
      find.text(
        'Scan the QR code with Google Authenticator, then enter a 6-digit code to confirm.',
      ),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);
  });

  testWidgets(
    'defaults lock screen to Vietnamese light and exposes language/theme controls',
    (tester) async {
      await tester.pumpWidget(
        EmblemVaultApp(storage: MemoryVaultStorage(), core: fastCore),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Tạo két sắt'), findsOneWidget);
      expect(find.text('Tiếng Việt'), findsOneWidget);
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.light,
      );

      await tester.tap(find.byType(DropdownButton<AppLanguage>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();
      expect(find.text('Create your vault'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.dark_mode_outlined));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
    },
  );

  testWidgets('file limits explain safety caps and device risks', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TransferLimitsDialog(
          text: AppText(AppLanguage.english),
          initial: TransferLimits.defaults,
        ),
      ),
    );
    expect(
      find.text(
        'These maximums are app safety caps, not a guarantee that the device has enough RAM or storage. Higher limits may slow the device, exhaust memory, freeze, or close the app; choose values for your device. If an operation fails, lower the limit or export the document for external processing.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Sliders are capped by the app safety limits.'),
      findsOneWidget,
    );
  });

  testWidgets('documents area has localized navigation and empty state', (
    tester,
  ) async {
    await openVault(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    expect(find.text('Documents'), findsWidgets);
    expect(find.text('No documents yet'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<int>));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('creates a real encrypted vault and shows empty state', (
    tester,
  ) async {
    await openVault(tester);
    expect(find.text('Your vault'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('No items yet'), findsOneWidget);
    expect(find.text('Add password'), findsWidgets);
  });

  testWidgets('adds and edits a password item through the UI', (tester) async {
    await openVault(tester);
    await tester.tap(find.text('Add password').first);
    await tester.pumpAndSettle();
    final fields = find.byType(flutter_material.TextField);
    final firstEditorField = fields.evaluate().length - 5;
    await tester.enterText(fields.at(firstEditorField), 'Personal email');
    await tester.enterText(
      fields.at(firstEditorField + 1),
      'alice@example.com',
    );
    await tester.enterText(fields.at(firstEditorField + 2), 'secret');
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Passwords').last);
    await tester.pumpAndSettle();
    expect(find.text('Personal email'), findsOneWidget);
  });

  testWidgets('opens an attachment preview after closing its list dialog', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
    );
    final item = VaultItem(
      id: 'item-1',
      title: 'Documents',
      attachments: const [
        VaultAttachment(id: 'attachment-1', name: 'sample.txt', size: 12),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AttachmentListDialog(
                  controller: controller,
                  item: item,
                  text: AppText(AppLanguage.english),
                  limits: TransferLimits.defaults,
                  parentContext: context,
                ),
              ),
              child: const Text('Open documents'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open documents'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('sample.txt'));
    await tester.pumpAndSettle();

    expect(find.byType(AttachmentPreviewDialog), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.byTooltip('Export'), findsOneWidget);
    controller.dispose();
  });
  testWidgets('cancels a transfer progress dialog cooperatively', (
    tester,
  ) async {
    ProgressOutcome? outcome;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                outcome = await runTransferWithProgress(
                  context,
                  AppText(AppLanguage.english),
                  (cancellation, onProgress) async {
                    onProgress(
                      const AttachmentProgress(completed: 1, total: 4),
                    );
                    while (!cancellation.isCancelled) {
                      await Future<void>.delayed(
                        const Duration(milliseconds: 1),
                      );
                    }
                  },
                );
              },
              child: const Text('Start transfer'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Start transfer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(find.text('Processing…'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(outcome, ProgressOutcome.canceled);
    expect(operationGuard.isActive, isFalse);
  });

  testWidgets('preview exposes accessible export and close actions', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'accessibility-item', title: 'Accessibility');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'sample.txt',
      data: [65, 66, 67],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPreviewDialog(
          controller: controller,
          itemId: item.id,
          attachment: attachment,
          text: AppText(AppLanguage.english),
          limits: TransferLimits.defaults,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Export'), findsOneWidget);
    expect(find.bySemanticsLabel('Cancel'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('renders semicolon CSV as a readable table with edit mode', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'csv-item', title: 'CSV');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'accounts.csv',
      data:
          'Username;Identifier;Location\nbooker12;9012;Manchester\n'.codeUnits,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPreviewDialog(
          controller: controller,
          itemId: item.id,
          attachment: attachment,
          text: AppText(AppLanguage.english),
          limits: TransferLimits.defaults,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Username'), findsOneWidget);
    expect(find.text('booker12'), findsOneWidget);
    expect(find.text('2 rows · 3 columns · ";" delimiter'), findsOneWidget);
    expect(find.byTooltip('Edit CSV'), findsOneWidget);

    await tester.tap(find.byTooltip('Edit CSV'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    controller.dispose();
  });

  testWidgets('malformed image preview shows a user-facing error', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'broken-image-item', title: 'Broken image');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'broken.png',
      data: [1, 2, 3, 4],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPreviewDialog(
          controller: controller,
          itemId: item.id,
          attachment: attachment,
          text: AppText(AppLanguage.english),
          limits: TransferLimits.defaults,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This image could not be rendered. It may be damaged or use an unsupported format; export it to open externally.',
      ),
      findsOneWidget,
    );
    controller.dispose();
  });

  testWidgets('malformed PDF preview shows a user-facing error', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'broken-pdf-item', title: 'Broken PDF');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'broken.pdf',
      data: [1, 2, 3, 4],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPreviewDialog(
          controller: controller,
          itemId: item.id,
          attachment: attachment,
          text: AppText(AppLanguage.english),
          limits: TransferLimits.defaults,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This PDF could not be rendered. It may be damaged, password-protected, or use an unsupported feature.',
      ),
      findsOneWidget,
    );
    controller.dispose();
  });

  testWidgets('deletes one or more attachments from the folder dialog', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'item-1', title: 'Documents');
    await controller.add(item);
    await controller.addAttachment(
      itemId: item.id,
      name: 'one.txt',
      data: [1, 2, 3],
    );
    await controller.addAttachment(
      itemId: item.id,
      name: 'two.txt',
      data: [4, 5, 6],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AttachmentListDialog(
                  controller: controller,
                  item: item,
                  text: AppText(AppLanguage.english),
                  limits: TransferLimits.defaults,
                  parentContext: context,
                ),
              ),
              child: const Text('Open documents'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open documents'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete document').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(item.attachments, hasLength(1));
    expect(item.attachments.single.name, 'two.txt');
    controller.dispose();
  });

  testWidgets('dashboard and Documents search share deep search settings', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'item-1', title: 'Project vault');
    await controller.add(item);
    await controller.addAttachment(
      itemId: item.id,
      name: 'roadmap.txt',
      data: 'launch milestone'.codeUnits,
    );
    const options = AdvancedSearchOptions();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OverviewPage(
            controller: controller,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults,
            onAdd: () {},
            searchOptions: options,
            onSearchOptionsChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, 'milestone');
    await tester.pumpAndSettle();
    expect(find.text('roadmap.txt'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocumentsPage(
            controller: controller,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults,
            searchOptions: options,
            onSearchOptionsChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'roadmap');
    await tester.pumpAndSettle();
    expect(find.text('roadmap.txt'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('clears populated search fields with the clear button', (
    tester,
  ) async {
    await openVault(tester);
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'temporary');
    await tester.pumpAndSettle();
    expect(find.byTooltip('Clear search'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Clear search'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
  });

  testWidgets('shows a specific message for legacy PPT preview', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'ppt-item', title: 'Legacy deck');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'legacy.ppt',
      data: [1, 2, 3, 4],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentPreviewDialog(
            controller: controller,
            itemId: item.id,
            attachment: attachment,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Legacy PPT preview is not supported. Export the file and open it with PowerPoint, WPS, or LibreOffice.',
      ),
      findsOneWidget,
    );
    controller.dispose();
  });

  testWidgets('rejects oversized text preview before opening bytes', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'large-text-item', title: 'Large text');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'large.txt',
      data: [1, 2, 3, 4],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentPreviewDialog(
            controller: controller,
            itemId: item.id,
            attachment: attachment,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults.copyWith(textPreviewBytes: 3),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This file exceeds the device preview limit. Export it to open externally.',
      ),
      findsOneWidget,
    );
    controller.dispose();
  });

  testWidgets('shows a categorized error for malformed Office preview', (
    tester,
  ) async {
    final controller = VaultController(
      storage: MemoryVaultStorage(),
      core: fastCore,
      attachments: MemoryAttachmentStorage(),
    );
    await controller.initialize();
    await controller.create('12345678');
    final item = VaultItem(id: 'broken-office-item', title: 'Broken Office');
    await controller.add(item);
    final attachment = await controller.addAttachment(
      itemId: item.id,
      name: 'broken.docx',
      data: [1, 2, 3, 4],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentPreviewDialog(
            controller: controller,
            itemId: item.id,
            attachment: attachment,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This Office file could not be rendered. It may use an unsupported feature or be damaged; export it to open in a dedicated Office app.',
      ),
      findsOneWidget,
    );
    controller.dispose();
  });

  testWidgets(
    'advanced search finds attachment content and password metadata',
    (tester) async {
      final controller = VaultController(
        storage: MemoryVaultStorage(),
        core: fastCore,
        attachments: MemoryAttachmentStorage(),
      );
      await controller.initialize();
      await controller.create('12345678');
      await controller.add(
        VaultItem(
          id: 'item-1',
          title: 'Personal vault',
          username: 'alice@example.com',
        ),
      );
      await controller.addAttachment(
        itemId: 'item-1',
        name: 'notes.txt',
        data: 'private launch checklist'.codeUnits,
        mimeType: 'text/plain',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AdvancedSearchPage(
            controller: controller,
            text: AppText(AppLanguage.english),
            limits: TransferLimits.defaults,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, 'launch');
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.text('notes.txt'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'alice@example.com');
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Personal vault'), findsOneWidget);
      controller.dispose();
    },
  );

  testWidgets('locks the vault and switches language and theme', (
    tester,
  ) async {
    await openVault(tester);
    await tester.tap(find.byTooltip('Lock vault'));
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), '12345678');
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(
      find.text('Check for new versions and release information'),
      findsOneWidget,
    );
    expect(find.text('App information, version, and features'), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<AppLanguage>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tiếng Việt').last);
    await tester.pumpAndSettle();
    expect(find.text('Ngôn ngữ'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.text('Chế độ tối'), findsWidgets);
  });

  testWidgets(
    'applies curated light/dark VaultPalette and password visibility toggle',
    (tester) async {
      await tester.pumpWidget(
        EmblemVaultApp(storage: MemoryVaultStorage(), core: fastCore),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme?.extension<VaultPalette>(), isNotNull);
      expect(app.darkTheme?.extension<VaultPalette>(), isNotNull);

      final fieldBefore = tester.widget<TextField>(
        find.byType(TextField).at(0),
      );
      expect(fieldBefore.obscureText, isTrue);

      await tester.tap(find.byIcon(Icons.visibility_outlined).first);
      await tester.pumpAndSettle();
      final fieldAfter = tester.widget<TextField>(find.byType(TextField).at(0));
      expect(fieldAfter.obscureText, isFalse);

      await tester.enterText(find.byType(TextField).at(0), '12345678');
      await tester.enterText(find.byType(TextField).at(1), '87654321');
      await tester.tap(find.text('Tạo'));
      await tester.pumpAndSettle();
      expect(find.text('Mật khẩu xác nhận không trùng khớp.'), findsOneWidget);
    },
  );

  testWidgets('auto-locks an idle unlocked vault at the selected duration', (
    tester,
  ) async {
    await tester.pumpWidget(
      EmblemVaultApp(
        storage: MemoryVaultStorage(),
        core: fastCore,
        initialLanguage: AppLanguage.english,
        initialAutoLockPolicy: const AutoLockPolicy(minutes: 1),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField).at(0), '12345678');
    await tester.enterText(find.byType(TextField).at(1), '12345678');
    await tester.tap(find.text('Create'));
    for (var i = 0; i < 20 && find.text('Your vault').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Your vault'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsOneWidget);
  });
  testWidgets('auto-locks the vault when app is backgrounded past policy', (
    tester,
  ) async {
    await openVault(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 6));
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsOneWidget);
  });

  testWidgets('Advanced Security reuses an existing Authenticator enrollment', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = MemoryVaultStorage();
    final totp = TotpAuthService(store: WidgetSecretStore());
    final setupController = VaultController(
      storage: storage,
      core: fastCore,
      totp: totp,
    );
    await setupController.initialize();
    await setupController.create('12345678');
    final setup = totp.beginSetup();
    final currentCode = totp.codeAt(
      setup.secret,
      DateTime.now().millisecondsSinceEpoch ~/ 30000,
    );
    await setupController.confirmTotpSetup(setup, '12345678', currentCode);
    await setupController.disableTotp('12345678', currentCode);
    setupController.dispose();

    await tester.pumpWidget(
      EmblemVaultApp(
        storage: storage,
        core: fastCore,
        totp: totp,
        initialLanguage: AppLanguage.english,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '12345678');
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    final advancedSwitch = find.ancestor(
      of: find.text('Advanced security'),
      matching: find.byType(SwitchListTile),
    );
    final advancedToggle = find.descendant(
      of: advancedSwitch,
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(advancedToggle);
    await tester.tap(advancedToggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    await tester.tap(find.text('Enable').last);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('Master password'),
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField).last, '12345678');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(find.text('Choose Authenticator setup'), findsOneWidget);
    await tester.tap(find.text('Use existing setup'));
    await tester.pumpAndSettle();
    expect(find.text('Set up two-step verification'), findsNothing);
    expect(find.text('6-digit code or recovery code'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, currentCode);
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(find.text('Set up two-step verification'), findsNothing);
    expect(find.text('Advanced security'), findsOneWidget);

    final totpSwitch = find.ancestor(
      of: find.text('Two-step verification (TOTP)'),
      matching: find.byType(SwitchListTile),
    );
    final totpToggle = find.descendant(
      of: totpSwitch,
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(totpToggle);
    await tester.tap(totpToggle);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('Master password'),
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField).last, '12345678');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('Disable two-step verification'),
      ),
      findsNWidgets(2),
    );
    await tester.enterText(find.byType(TextField).last, currentCode);
    await tester.tap(find.text('Disable two-step verification').last);
    await tester.pumpAndSettle();
    expect(await totp.isEnabled, isTrue);
    final advancedAfter = find.descendant(
      of: find.ancestor(
        of: find.text('Advanced security'),
        matching: find.byType(SwitchListTile),
      ),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(advancedAfter).value, isFalse);
  });

  testWidgets(
    'two-step unlock prompts for TOTP only after a valid password, and Settings separates/orders flows',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = MemoryVaultStorage();
      final totp = TotpAuthService(store: WidgetSecretStore());
      final setupController = VaultController(
        storage: storage,
        core: fastCore,
        totp: totp,
      );
      await setupController.initialize();
      await setupController.create('12345678');
      final setup = totp.beginSetup();
      final currentCode = totp.codeAt(
        setup.secret,
        DateTime.now().millisecondsSinceEpoch ~/ 30000,
      );
      await setupController.confirmTotpSetup(setup, '12345678', currentCode);
      setupController.dispose();

      await tester.pumpWidget(
        EmblemVaultApp(
          storage: storage,
          core: fastCore,
          totp: totp,
          initialLanguage: AppLanguage.english,
        ),
      );
      await tester.pumpAndSettle();

      // LockScreen should not pre-render the TOTP input before password verification.
      expect(find.text('Unlock your vault'), findsOneWidget);
      expect(find.text('6-digit code or recovery code'), findsNothing);

      // Wrong password must fail immediately without opening TOTP dialog.
      await tester.enterText(find.byType(TextField).first, 'wrong-pass');
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Unable to unlock vault.'), findsOneWidget);
      expect(find.text('6-digit code or recovery code'), findsNothing);

      // Correct password opens the TOTP prompt dialog and unlocks.
      await tester.enterText(find.byType(TextField).first, '12345678');
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('6-digit code or recovery code'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, currentCode);
      await tester.tap(find.text('Unlock').last);
      await tester.pumpAndSettle();
      expect(find.text('Your vault'), findsOneWidget);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();

      // Advanced Security must validate the master password before opening any TOTP prompt.
      final advancedSwitch = find.ancestor(
        of: find.text('Advanced security'),
        matching: find.byType(SwitchListTile),
      );
      final advancedToggle = find.descendant(
        of: advancedSwitch,
        matching: find.byType(Switch),
      );
      await tester.ensureVisible(advancedToggle);
      await tester.tap(advancedToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).last);
      await tester.pump();
      await tester.tap(find.text('Enable').last);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.text('Master password'),
        ),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).last, 'wrong-pass');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Unable to unlock vault.'), findsOneWidget);
      expect(find.text('6-digit code or recovery code'), findsNothing);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();

      // Verify recovery codes row + divider + regeneration flow.
      final recoveryTile = find.ancestor(
        of: find.text('Recovery codes'),
        matching: find.byType(ListTile),
      );
      await tester.ensureVisible(recoveryTile);
      expect(recoveryTile, findsOneWidget);
      expect(find.text('10/10 recovery codes remaining'), findsOneWidget);

      // Regenerate recovery codes: password first, then Authenticator code with Confirm button.
      await tester.tap(find.byTooltip('Regenerate recovery codes'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Master password'),
        ),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).last, '12345678');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('6-digit Authenticator code'), findsOneWidget);
      expect(find.text('Disable two-step verification'), findsNothing);
      await tester.enterText(find.byType(TextField).last, currentCode);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Recovery codes'), findsWidgets);
      expect(
        find.text(
          'Save these 10 codes somewhere safe. Each code can be used only once.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // Disable TOTP: password first, then TOTP code dialog.
      final totpSwitch = find.ancestor(
        of: find.text('Two-step verification (TOTP)'),
        matching: find.byType(SwitchListTile),
      );
      final totpToggle = find.descendant(
        of: totpSwitch,
        matching: find.byType(Switch),
      );
      await tester.ensureVisible(totpToggle);
      await tester.tap(totpToggle);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Master password'),
        ),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).last, '12345678');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Disable two-step verification'), findsWidgets);
      await tester.enterText(find.byType(TextField).last, currentCode);
      await tester.tap(find.text('Disable two-step verification').last);
      await tester.pumpAndSettle();
      expect(find.text('Two-step verification disabled.'), findsOneWidget);

      // A retained enrollment can be reused, or replaced with a fresh QR setup.
      await tester.ensureVisible(totpToggle);
      await tester.tap(totpToggle);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '12345678');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Choose Authenticator setup'), findsOneWidget);
      expect(find.text('Use existing setup'), findsOneWidget);
      expect(find.text('Create new setup'), findsOneWidget);
      await tester.tap(find.text('Create new setup'));
      await tester.pumpAndSettle();
      expect(find.text('Set up two-step verification'), findsOneWidget);
      expect(
        find.text(
          'Scan the QR code with Google Authenticator, then enter a 6-digit code to confirm.',
        ),
        findsOneWidget,
      );
    },
  );
}
