import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive_plus/archive_plus.dart' as archive_plus;
import 'package:archive/archive.dart' as aes_archive;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_office/flutter_office.dart' as office;
import 'package:flutter/services.dart' as services;
import 'package:flutter/foundation.dart' as foundation;
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter_material;
import 'package:flutter_localizations/flutter_localizations.dart'
    as flutter_localizations;
import 'package:material_ui/material_ui.dart';
import 'package:material_ui/material_ui.dart' as material_ui;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';
import 'update_service.dart';

import 'vault_core/app_storage.dart';
import 'vault_core/auto_lock_policy.dart';
import 'vault_core/attachment_transfer.dart';
import 'vault_core/archive_inspector.dart';
import 'vault_core/biometric_unlock.dart';
import 'vault_core/clipboard_guard.dart';
import 'vault_core/csv_document.dart';
import 'vault_core/vault_attachment_store.dart';
import 'vault_core/vault_controller.dart';
import 'vault_core/vault_core.dart';
import 'vault_core/vault_file_store.dart';
import 'vault_core/vault_snapshot.dart';
import 'vault_core/vault_snapshot_bundle.dart';
import 'vault_core/office_document.dart';
import 'vault_core/transfer_limits.dart';
import 'vault_core/totp_auth.dart';
import 'vault_core/user_preferences.dart';

enum AppLanguage { english, vietnamese }

final clipboardGuard = ClipboardGuard();

final _legacyAttachmentDate = DateTime.fromMillisecondsSinceEpoch(
  0,
  isUtc: true,
);

String snapshotFileName([DateTime? timestamp]) {
  final value = (timestamp ?? DateTime.now()).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return 'emblem-vault-${value.year}-${two(value.month)}-${two(value.day)}'
      '_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.evsn';
}

String advancedSnapshotFileName([DateTime? timestamp]) {
  final value = (timestamp ?? DateTime.now()).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return 'emblem-vault-advanced-${value.year}-${two(value.month)}-${two(value.day)}'
      '_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.evsn';
}

String snapshotBundleFileName([DateTime? timestamp]) {
  final value = (timestamp ?? DateTime.now()).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return 'emblem-vault-${value.year}-${two(value.month)}-${two(value.day)}'
      '_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.evault.zip';
}

String advancedSnapshotBundleFileName([DateTime? timestamp]) {
  final value = (timestamp ?? DateTime.now()).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return 'emblem-vault-advanced-${value.year}-${two(value.month)}-${two(value.day)}'
      '_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.evault.zip';
}

String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = -1;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final digits = value >= 100
      ? 0
      : value >= 10
      ? 1
      : 2;
  final formatted = value.toStringAsFixed(digits).replaceFirst('.', ',');
  return '$formatted ${units[unitIndex]}';
}

enum ProgressOutcome { completed, canceled, failed }

class _OperationGuard extends ChangeNotifier {
  int _active = 0;
  int _nextRegistration = 0;
  final Map<int, VoidCallback> _cancelCallbacks = {};
  Completer<void>? _idleCompleter;

  bool get isActive => _active > 0;

  VoidCallback register(VoidCallback cancel) {
    final id = _nextRegistration++;
    _active++;
    _cancelCallbacks[id] = cancel;
    _idleCompleter ??= Completer<void>();
    notifyListeners();
    var registered = true;
    return () {
      if (!registered) return;
      registered = false;
      _cancelCallbacks.remove(id);
      exit();
    };
  }

  void exit() {
    if (_active == 0) return;
    _active--;
    if (_active == 0) {
      final completer = _idleCompleter;
      _idleCompleter = null;
      if (completer != null && !completer.isCompleted) completer.complete();
    }
    notifyListeners();
  }

  void cancelAll() {
    for (final cancel in List<VoidCallback>.from(_cancelCallbacks.values)) {
      cancel();
    }
  }

  Future<void> waitForIdle() async {
    final completer = _idleCompleter;
    if (_active == 0 || completer == null) return;
    await completer.future;
  }
}

final operationGuard = _OperationGuard();

Future<void> requestManualLock(VaultController controller) async {
  if (operationGuard.isActive) {
    operationGuard.cancelAll();
    await operationGuard.waitForIdle();
  }
  controller.lock();
}

void showOperationMessage(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<void> showSnapshotFailureDetails(
  BuildContext context,
  AppText text,
  String stage,
  Object error,
) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: Text(text.snapshotFailureDialogTitle),
      content: SingleChildScrollView(
        child: SelectableText(
          '${text.snapshotFailureStage(stage)}\n\n${text.snapshotFailureDetails(error)}',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(text.snapshotFailureDialogClose),
        ),
      ],
    ),
  );
}

Future<ProgressOutcome> runTransferWithProgress(
  BuildContext context,
  AppText text,
  Future<void> Function(
    AttachmentCancellationToken cancellation,
    void Function(AttachmentProgress progress) onProgress,
  )
  operation, {
  String? label,
  int progressOffset = 0,
  int progressTotal = 1,
}) async {
  final cancellation = AttachmentCancellationToken();
  final unregisterOperation = operationGuard.register(cancellation.cancel);
  final progress = ValueNotifier<AttachmentProgress>(
    const AttachmentProgress(completed: 0, total: 0),
  );
  var dialogOpen = true;
  var canceled = false;
  Object? failure;
  AttachmentProgress? latestProgress;
  var lastProgressPaint = DateTime.fromMillisecondsSinceEpoch(0);
  void reportProgress(AttachmentProgress value) {
    latestProgress = value;
    final now = DateTime.now();
    final isComplete = value.total > 0 && value.completed >= value.total;
    if (isComplete || now.difference(lastProgressPaint).inMilliseconds >= 100) {
      lastProgressPaint = now;
      progress.value = value;
    }
  }

  final dialogResult = showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: Text(text.processing),
      content: ValueListenableBuilder<AttachmentProgress>(
        valueListenable: progress,
        builder: (context, value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              label: text.processing,
              child: LinearProgressIndicator(
                value: value.total > 0
                    ? ((progressOffset + value.fraction) / progressTotal).clamp(
                        0,
                        1,
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 12),
            if (label != null) ...[
              Text(label, textAlign: TextAlign.center),
              const SizedBox(height: 6),
            ],
            Text(
              value.total > 0
                  ? '${(value.fraction * 100).toStringAsFixed(0)}% · ${progressOffset + 1}/$progressTotal'
                  : text.processing,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            canceled = true;
            dialogOpen = false;
            cancellation.cancel();
            Navigator.pop(dialogContext, false);
          },
          child: Text(text.cancel),
        ),
      ],
    ),
  );

  try {
    await operation(cancellation, reportProgress);
  } catch (error) {
    failure = error;
  }

  if (latestProgress != null) {
    progress.value = latestProgress!;
  }

  if (dialogOpen && context.mounted) {
    dialogOpen = false;
    Navigator.of(context, rootNavigator: true).pop(true);
  }
  await dialogResult;
  progress.dispose();
  final outcome = failure != null && !canceled
      ? ProgressOutcome.failed
      : canceled
      ? ProgressOutcome.canceled
      : ProgressOutcome.completed;
  unregisterOperation();
  return outcome;
}

class SnapshotFileException implements Exception {
  const SnapshotFileException(this.message);

  final String message;
}

class SnapshotBundlePasswordRequired implements Exception {
  const SnapshotBundlePasswordRequired();
}

class SnapshotImportPayload {
  const SnapshotImportPayload({required this.snapshotBytes, this.recoveryCode});

  final List<int> snapshotBytes;
  final String? recoveryCode;
}

Future<List<int>> _encodeSnapshotBundleInIsolate(
  Map<String, Object?> input,
) async {
  return const VaultSnapshotBundleCodec().encode(
    snapshotBytes: List<int>.from(input['snapshotBytes']! as List<int>),
    recoveryCode: input['recoveryCode'] as String?,
    password: input['password'] as String?,
  );
}

Future<Map<String, Object?>> _decodeSnapshotMetadataInIsolate(
  List<int> bytes,
) async {
  final snapshot = const VaultSnapshotCodec().decode(bytes);
  return {
    'requiresTotp': snapshot.requiresTotp,
    'securityProfile': snapshot.securityProfile,
  };
}

Future<VaultSnapshot> readSnapshotMetadata(List<int> bytes) async {
  final metadata = await Isolate.run(
    () => _decodeSnapshotMetadataInIsolate(bytes),
  );
  return VaultSnapshot(
    envelope: const [],
    attachments: const {},
    requiresTotp: metadata['requiresTotp'] == true,
    securityProfile: metadata['securityProfile'] as String? ?? 'standard',
  );
}

Future<SnapshotImportPayload> readSnapshotImportFile(
  PlatformFile file, {
  String? bundlePassword,
}) async {
  final size = await file.length();
  if (size == null || size > 160 * 1024 * 1024) {
    throw const FormatException();
  }
  final bytes = await file.readAsBytes();
  final result = await Isolate.run(
    () => _decodeSnapshotImportInIsolate({
      'bytes': bytes,
      'password': bundlePassword,
    }),
  );
  switch (result['kind']) {
    case 'payload':
      return SnapshotImportPayload(
        snapshotBytes: List<int>.from(result['snapshotBytes']! as List<int>),
        recoveryCode: result['recoveryCode'] as String?,
      );
    case 'bundlePasswordRequired':
      throw const SnapshotBundlePasswordRequired();
    default:
      throw SnapshotFileException(
        result['message'] as String? ?? 'Invalid vault snapshot or bundle',
      );
  }
}

bool _zipHasEncryptionFlag(List<int> bytes) {
  if (bytes.length < 8 ||
      bytes[0] != 0x50 ||
      bytes[1] != 0x4b ||
      bytes[2] != 0x03 ||
      bytes[3] != 0x04) {
    return false;
  }
  final flags = bytes[6] | (bytes[7] << 8);
  return flags & 0x0001 != 0;
}

Future<Map<String, Object?>> _decodeSnapshotImportInIsolate(
  Map<String, Object?> input,
) async {
  final bytes = List<int>.from(input['bytes']! as List<int>);
  final password = input['password'] as String?;
  try {
    final bundle = const VaultSnapshotBundleCodec().decode(
      bytes,
      password: password,
    );
    return {
      'kind': 'payload',
      'snapshotBytes': bundle.snapshotBytes,
      'recoveryCode': bundle.recoveryCode,
    };
  } catch (_) {
    try {
      const VaultSnapshotCodec().decode(bytes);
      return {'kind': 'payload', 'snapshotBytes': bytes};
    } on VaultException catch (error) {
      if (_zipHasEncryptionFlag(bytes)) {
        return {
          'kind': password == null || password.isEmpty
              ? 'bundlePasswordRequired'
              : 'error',
          'message': error.message,
        };
      }
      return {'kind': 'error', 'message': error.message};
    } catch (_) {
      if (_zipHasEncryptionFlag(bytes)) {
        return {
          'kind': password == null || password.isEmpty
              ? 'bundlePasswordRequired'
              : 'error',
          'message': 'Invalid snapshot bundle password',
        };
      }
      return {'kind': 'error', 'message': 'Invalid vault snapshot or bundle'};
    }
  }
}

Future<List<int>> readSnapshotFile(PlatformFile file) async {
  final payload = await readSnapshotImportFile(file);
  return payload.snapshotBytes;
}

Future<SnapshotImportPayload> readSnapshotImportWithProgress(
  BuildContext context,
  AppText text,
  PlatformFile file, {
  String? bundlePassword,
}) async {
  SnapshotImportPayload? payload;
  Object? failure;
  final outcome = await runBlockingProgress(
    context,
    text.importingBackup,
    text.importingBackupHint,
    () async {
      try {
        payload = await readSnapshotImportFile(
          file,
          bundlePassword: bundlePassword,
        );
      } catch (error) {
        failure = error;
        rethrow;
      }
    },
  );
  if (outcome != ProgressOutcome.completed) {
    throw failure ?? const SnapshotFileException('Unable to read snapshot');
  }
  return payload!;
}

Future<bool> restoreSnapshotWithTotpRetry({
  required BuildContext context,
  required AppText text,
  required VaultSnapshot snapshot,
  required Future<String?> Function(String value)? validateTotp,
  required Future<void> Function(String? totpCode) restore,
}) async {
  final needsTotp =
      snapshot.requiresTotp && snapshot.securityProfile != 'advanced';
  while (true) {
    String? totpCode;
    if (needsTotp) {
      if (!context.mounted) return false;
      totpCode = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _TotpCodeDialog(
          text: text,
          title: text.twoStepAuth,
          labelText: text.twoStepCode,
          keyboardType: TextInputType.number,
          validate: validateTotp,
        ),
      );
      if (totpCode == null || totpCode.isEmpty || !context.mounted) {
        return false;
      }
    }
    if (!context.mounted) return false;
    Object? failure;
    final outcome = await runBlockingProgress(
      context,
      text.importingBackup,
      text.importingBackupHint,
      () async {
        try {
          await restore(totpCode);
        } catch (error) {
          failure = error;
          rethrow;
        }
      },
    );
    if (outcome == ProgressOutcome.completed) return true;
    if (outcome == ProgressOutcome.canceled) return false;
    if (failure is VaultException &&
        (failure as VaultException).message ==
            'Invalid two-step verification code') {
      if (!needsTotp) throw failure!;
      if (!context.mounted) return false;
      showOperationMessage(context, text.twoStepRetryHint);
      continue;
    }
    throw failure ?? const SnapshotFileException('Snapshot restore failed');
  }
}

Future<TotpTransferData?> requestTotpTransfer(
  BuildContext context,
  VaultController controller,
  AppText text,
  VaultSnapshot snapshot,
) async {
  if (!snapshot.requiresTotp || await controller.totpEnabled) return null;
  final setup = controller.beginTotpSetup();
  if (setup == null || !context.mounted) return null;
  return showDialog<TotpTransferData>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _TotpTransferDialog(text: text, setup: setup),
  );
}

Future<ProgressOutcome> runBlockingProgress(
  BuildContext context,
  String title,
  String message,
  Future<void> Function() operation,
) async {
  var aborted = false;
  NavigatorState? dialogNavigator;
  final unregisterOperation = operationGuard.register(() {
    aborted = true;
    final navigator = dialogNavigator;
    if (navigator != null && navigator.mounted && navigator.canPop()) {
      navigator.pop();
    }
  });
  final navigatorReady = Completer<NavigatorState>();
  final dialogFuture = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      final navigator = Navigator.of(dialogContext);
      if (!navigatorReady.isCompleted) navigatorReady.complete(navigator);
      return AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LinearProgressIndicator(),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      );
    },
  );
  dialogNavigator = await navigatorReady.future;
  await Future<void>.delayed(Duration.zero);
  Object? failure;
  try {
    await operation();
  } catch (error) {
    failure = error;
  } finally {
    final navigator = dialogNavigator;
    if (navigator.mounted && navigator.canPop()) {
      navigator.pop();
    }
    await dialogFuture;
  }
  final outcome = aborted
      ? ProgressOutcome.canceled
      : failure == null
      ? ProgressOutcome.completed
      : ProgressOutcome.failed;
  unregisterOperation();
  return outcome;
}

class AppText {
  const AppText(this.language);

  final AppLanguage language;
  bool get _vi => language == AppLanguage.vietnamese;
  String get appName => 'Emblem Vault';
  String get vault => _vi ? 'Két sắt' : 'Vault';
  String get passwords => _vi ? 'Mật khẩu' : 'Passwords';
  String get documents => _vi ? 'Tài liệu' : 'Documents';
  String get favorites => _vi ? 'Yêu thích' : 'Favorites';
  String get settings => _vi ? 'Cài đặt' : 'Settings';
  String get dashboard => _vi ? 'Tổng quan' : 'Overview';
  String get languageLabel => _vi ? 'Ngôn ngữ' : 'Language';
  String get theme => _vi ? 'Giao diện' : 'Theme';
  String get lightMode => _vi ? 'Chế độ sáng' : 'Light mode';
  String get darkMode => _vi ? 'Chế độ tối' : 'Dark mode';
  String get lockVault => _vi ? 'Khóa két sắt' : 'Lock vault';
  String get createVault => _vi ? 'Tạo két sắt' : 'Create your vault';
  String get unlockVault => _vi ? 'Mở khóa két sắt' : 'Unlock your vault';
  String get masterPassword => _vi ? 'Mật khẩu chính' : 'Master password';
  String get confirmPassword => _vi ? 'Xác nhận mật khẩu' : 'Confirm password';
  String get create => _vi ? 'Tạo' : 'Create';
  String get unlock => _vi ? 'Mở khóa' : 'Unlock';
  String get passwordHint => _vi ? 'Ít nhất 8 ký tự' : 'At least 8 characters';
  String get unlockPasswordHint =>
      _vi ? 'Nhập mật khẩu chính' : 'Enter your master password';
  String get lockSubtitle => _vi
      ? 'Mật khẩu chính bảo vệ dữ liệu cục bộ của bạn.'
      : 'Your master password protects your local data.';
  String get greeting => _vi ? 'Két sắt của bạn' : 'Your vault';
  String get dashboardSubtitle => _vi
      ? 'Dữ liệu được lưu trữ cục bộ và mã hóa.'
      : 'Data is stored locally and encrypted.';
  String get recentItems => _vi ? 'Mục gần đây' : 'Recent items';
  String get addPassword => _vi ? 'Thêm mật khẩu' : 'Add password';
  String get editPassword => _vi ? 'Sửa mật khẩu' : 'Edit password';
  String get title => _vi ? 'Tiêu đề' : 'Title';
  String get username => _vi ? 'Tên đăng nhập' : 'Username';
  String get password => _vi ? 'Mật khẩu' : 'Password';
  String get website => _vi ? 'Trang web' : 'Website';
  String get notes => _vi ? 'Ghi chú' : 'Notes';
  String get save => _vi ? 'Lưu' : 'Save';
  String get cancel => _vi ? 'Hủy' : 'Cancel';
  String get delete => _vi ? 'Xóa' : 'Delete';
  String get search => _vi ? 'Tìm kiếm' : 'Search';
  String get clearSearch => _vi ? 'Xóa tìm kiếm' : 'Clear search';
  String get advancedSearch => _vi ? 'Tìm kiếm mở rộng' : 'Advanced search';
  String get searchPasswords => _vi ? 'Thông tin mật khẩu' : 'Password details';
  String get searchAttachments => _vi ? 'Tên tài liệu' : 'Attachment names';
  String get searchContent =>
      _vi ? 'Nội dung văn bản/Office' : 'Text/Office content';
  String get searchNotes => _vi ? 'Ghi chú' : 'Notes';
  String get favoritesOnly => _vi ? 'Chỉ mục yêu thích' : 'Favorites only';
  String get searchHintAdvanced => _vi
      ? 'Nhập từ khóa, tên file hoặc nội dung…'
      : 'Search keywords, file names, or content…';
  String get searchContentHint => _vi
      ? 'Tìm nội dung trong TXT, Markdown, CSV, JSON, XML, PDF và Office cơ bản. Ảnh/tệp nén chỉ tìm theo tên file.'
      : 'Content search covers TXT, Markdown, CSV, JSON, XML, PDF, and basic Office. Images/archives match by filename only.';
  String get searchNoResults =>
      _vi ? 'Không tìm thấy kết quả.' : 'No matching results.';
  String get searchBusy =>
      _vi ? 'Đang tìm trong tài liệu…' : 'Searching document contents…';
  String get searchOpenDocument => _vi ? 'Mở tài liệu' : 'Open document';
  String get searchResultPassword => _vi ? 'Mục mật khẩu' : 'Password item';
  String get searchResultDocument => _vi ? 'Tài liệu' : 'Document';
  String get officeBasicWarning => _vi
      ? 'Office chỉ được xem an toàn trong vault. Hãy xuất file để chỉnh sửa bằng ứng dụng chuyên dụng; bố cục và định dạng nâng cao được giữ nguyên trong file gốc.'
      : 'Office files are view-only in the vault. Export the file to edit it in a dedicated app; the original layout and advanced formatting remain intact.';
  String searchMatchSource(String source) {
    final labels = <String, String>{
      'password': _vi ? 'mật khẩu' : 'password',
      'favorite': _vi ? 'yêu thích' : 'favorite',
      'filename': _vi ? 'tên file' : 'filename',
      'content': _vi ? 'nội dung' : 'content',
      ' + ': _vi ? ' + ' : ' + ',
    };
    var result = source;
    for (final entry in labels.entries) {
      result = result.replaceAll(entry.key, entry.value);
    }
    return result;
  }

  String get noItems => _vi ? 'Chưa có mục nào' : 'No items yet';
  String get noItemsHint => _vi
      ? 'Thêm mật khẩu đầu tiên để bắt đầu.'
      : 'Add your first password to get started.';
  String get noDocuments => _vi ? 'Chưa có tài liệu' : 'No documents yet';
  String get noDocumentsHint => _vi
      ? 'Đính kèm tài liệu từ một mục mật khẩu để xem tại đây.'
      : 'Attach a document to a password item to see it here.';
  String get noFavorites => _vi ? 'Chưa có mục yêu thích' : 'No favorites yet';
  String get favoritesHint => _vi
      ? 'Các mục yêu thích sẽ xuất hiện ở đây.'
      : 'Favorite items will appear here.';
  String get biometric => _vi ? 'Mở khóa sinh trắc học' : 'Biometric unlock';
  String get biometricHint => _vi
      ? 'Yêu cầu xác thực vân tay, khuôn mặt hoặc mã thiết bị.'
      : 'Requires fingerprint, face, or device authentication.';
  String get biometricUnavailable => _vi
      ? 'Thiết bị chưa hỗ trợ hoặc chưa thiết lập.'
      : 'Not supported or not configured on this device.';
  String get biometricEnableFailed => _vi
      ? 'Không thể bật sinh trắc học. Hãy kiểm tra khóa màn hình và thử lại.'
      : 'Biometric unlock could not be enabled. Check your screen lock and try again.';
  String get useBiometric => _vi ? 'Dùng sinh trắc học' : 'Use biometrics';
  String get twoStepAuth =>
      _vi ? 'Xác thực hai bước (TOTP)' : 'Two-step verification (TOTP)';
  String get twoStepHint => _vi
      ? 'Yêu cầu mã từ Google Authenticator mỗi lần mở khóa vault.'
      : 'Require a Google Authenticator code every time the vault is unlocked.';
  String get twoStepUnavailable => _vi
      ? 'Chưa thiết lập xác thực hai bước.'
      : 'Two-step verification is not configured.';
  String get twoStepCode => _vi
      ? 'Mã xác thực 6 số hoặc mã dự phòng'
      : '6-digit code or recovery code';
  String get twoStepSetup =>
      _vi ? 'Thiết lập xác thực hai bước' : 'Set up two-step verification';
  String get twoStepSetupHint => _vi
      ? 'Quét mã QR bằng Google Authenticator, sau đó nhập mã 6 số để xác nhận.'
      : 'Scan the QR code with Google Authenticator, then enter a 6-digit code to confirm.';
  String get twoStepChooseEnrollment =>
      _vi ? 'Chọn cách thiết lập Authenticator' : 'Choose Authenticator setup';
  String get twoStepChooseEnrollmentHint => _vi
      ? 'Bạn đã có thông tin Authenticator đã lưu. Nếu không còn truy cập Google Authenticator cũ, hãy tạo thiết lập mới.'
      : 'An Authenticator enrollment is already saved. Create a new setup if you no longer have access to the old Google Authenticator.';
  String get twoStepUseExisting =>
      _vi ? 'Dùng thiết lập hiện tại' : 'Use existing setup';
  String get twoStepCreateNew => _vi ? 'Tạo thiết lập mới' : 'Create new setup';
  String get twoStepConfirm => _vi ? 'Xác nhận và bật' : 'Confirm and enable';
  String get twoStepRecoveryTitle => _vi ? 'Mã dự phòng' : 'Recovery codes';
  String get twoStepRecoveryHint => _vi
      ? 'Lưu 10 mã này ở nơi an toàn. Mỗi mã chỉ dùng được một lần.'
      : 'Save these 10 codes somewhere safe. Each code can be used only once.';
  String recoveryCodesRemaining(int count) =>
      _vi ? 'Còn $count/10 mã dự phòng' : '$count/10 recovery codes remaining';
  String get recoveryCodesWarning => _vi
      ? 'Sắp hết mã dự phòng. Hãy tạo một bộ mã mới khi còn quyền truy cập Authenticator.'
      : 'Recovery codes are running low. Generate a new set while you still have Authenticator access.';
  String get recoveryCodesExhausted => _vi
      ? 'Đã dùng hết mã dự phòng. Chỉ có thể tạo lại bằng mật khẩu chính và mã Authenticator hiện tại.'
      : 'All recovery codes are used. A new set requires your master password and current Authenticator code.';
  String get regenerateRecoveryCodes =>
      _vi ? 'Tạo lại mã dự phòng' : 'Regenerate recovery codes';
  String get recoveryRenewalTitle =>
      _vi ? 'Bắt buộc tạo lại mã dự phòng' : 'Recovery codes must be renewed';
  String get recoveryRenewalHint => _vi
      ? 'Bạn chỉ còn một mã dự phòng hoặc đã dùng hết. Hãy tạo bộ 10 mã mới ngay bây giờ để tránh mất quyền truy cập khi không có Authenticator.'
      : 'You have one or no recovery codes left. Create a new set of 10 now to avoid losing access if Authenticator is unavailable.';
  String get recoveryRenewalFailed => _vi
      ? 'Không thể tự động tạo mã mới. Hãy thử lại để tiếp tục.'
      : 'Automatic recovery-code renewal failed. Try again to continue.';
  String recoveryCodesFileName([DateTime? timestamp]) {
    final value = (timestamp ?? DateTime.now()).toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return 'emblem-vault-recovery-codes-${value.year}-${two(value.month)}-'
        '${two(value.day)}_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.txt';
  }

  String get recoveryCodesCopied =>
      _vi ? 'Đã sao chép mã dự phòng.' : 'Recovery codes copied.';
  String get exportRecoveryCodes =>
      _vi ? 'Xuất mã dự phòng' : 'Export recovery codes';
  String get recoveryCodesExported =>
      _vi ? 'Đã xuất file mã dự phòng.' : 'Recovery codes exported.';
  String get recoveryCodesExportCanceled =>
      _vi ? 'Đã hủy xuất mã dự phòng.' : 'Recovery-code export canceled.';
  String get recoveryCodesExportFailed =>
      _vi ? 'Không thể xuất mã dự phòng.' : 'Unable to export recovery codes.';
  String get recoveryCodesAutoRenewed => _vi
      ? 'Đã tự động tạo bộ mã dự phòng mới'
      : 'New recovery codes were generated automatically';
  String get recoveryCodesAutoRenewedHint => _vi
      ? 'Bộ mã cũ đã được thay thế vì bạn chỉ còn một mã hoặc đã dùng hết. Hãy lưu 10 mã mới ở nơi an toàn.'
      : 'The old set was replaced because one or no codes remained. Save the 10 new codes somewhere safe.';
  String get regenerateRecoveryHint => _vi
      ? 'Bộ mã cũ sẽ bị vô hiệu hóa ngay lập tức.'
      : 'The old set will be invalidated immediately.';
  String get twoStepTransfer => _vi
      ? 'Thiết lập lại xác thực trên thiết bị này'
      : 'Set up verification on this device';
  String get twoStepTransferHint => _vi
      ? 'Bản sao lưu yêu cầu xác thực hai bước. Nhập một mã dự phòng cũ, sau đó quét QR mới và nhập mã mới để chuyển an toàn sang thiết bị này.'
      : 'This backup requires two-step verification. Enter one old recovery code, then scan the new QR code and enter its code to transfer safely to this device.';
  String get previousRecoveryCode =>
      _vi ? 'Mã dự phòng cũ' : 'Previous recovery code';
  String get newAuthenticatorCode =>
      _vi ? 'Mã Authenticator mới' : 'New Authenticator code';
  String get twoStepDisable =>
      _vi ? 'Tắt xác thực hai bước' : 'Disable two-step verification';
  String get twoStepDisableHint => _vi
      ? 'Nhập mã TOTP hiện tại hoặc mã dự phòng để tắt tính năng này.'
      : 'Enter the current TOTP or a recovery code to disable this feature.';
  String get twoStepVerifyHint => _vi
      ? 'Nhập mã xác thực 6 số từ Authenticator hoặc mã dự phòng.'
      : 'Enter the 6-digit Authenticator code or a recovery code.';
  String get twoStepUnlockHint => _vi
      ? 'Mật khẩu chính hợp lệ. Nhập mã xác thực 6 số hoặc mã dự phòng để tiếp tục.'
      : 'Master password verified. Enter your 6-digit code or a recovery code to continue.';
  String get twoStepAuthenticatorCodeLabel =>
      _vi ? 'Mã Authenticator 6 số' : '6-digit Authenticator code';
  String get regenerateRecoveryAuthenticatorHint => _vi
      ? 'Nhập mã 6 số hiện tại trên Google Authenticator. Bộ mã dự phòng cũ sẽ bị vô hiệu hóa ngay lập tức.'
      : 'Enter the current 6-digit code from Google Authenticator. Your old recovery codes will be invalidated immediately.';
  String get twoStepEnabled =>
      _vi ? 'Đã bật xác thực hai bước.' : 'Two-step verification enabled.';
  String get twoStepDisabled =>
      _vi ? 'Đã tắt xác thực hai bước.' : 'Two-step verification disabled.';
  String get twoStepFailed => _vi
      ? 'Mã không đúng hoặc đã hết hạn. Hãy thử lại.'
      : 'The code is invalid or expired. Try again.';
  String autoLockLabel(int minutes) =>
      _vi ? 'Sau $minutes phút' : 'After $minutes minutes';
  String get autoLockTitle => _vi ? 'Tự động khóa' : 'Auto-lock';
  String get autoLock => autoLockTitle;
  String get fiveMinutes => autoLockLabel(5);
  String get english => 'English';
  String get vietnamese => 'Tiếng Việt';
  String get emptyField => _vi ? 'Vui lòng nhập tiêu đề.' : 'Enter a title.';
  String get passwordSaved => _vi ? 'Đã lưu mật khẩu.' : 'Password saved.';
  String get deleteConfirm => _vi ? 'Xóa mục này?' : 'Delete this item?';
  String get deleteAttachment => _vi ? 'Xóa tài liệu' : 'Delete document';
  String deleteAttachmentConfirm(String name) => _vi
      ? 'Xóa tài liệu "$name" khỏi vault?'
      : 'Delete "$name" from the vault?';
  String get deleteSelectedAttachments =>
      _vi ? 'Xóa tài liệu đã chọn' : 'Delete selected documents';
  String selectedAttachments(int count) =>
      _vi ? 'Đã chọn $count tài liệu' : '$count documents selected';
  String get attachmentDeleted =>
      _vi ? 'Đã xóa tài liệu.' : 'Document deleted.';
  String attachmentsDeleted(int count) =>
      _vi ? 'Đã xóa $count tài liệu.' : '$count documents deleted.';
  String get attachmentDeleteFailed =>
      _vi ? 'Không thể xóa tài liệu.' : 'Unable to delete document.';
  String get attach => _vi ? 'Đính kèm tài liệu' : 'Attach document';
  String get attachmentAdded =>
      _vi ? 'Đã mã hóa và lưu tài liệu.' : 'Document encrypted and saved.';
  String get attachmentFailed =>
      _vi ? 'Không thể nhập tài liệu.' : 'Unable to import document.';
  String get attachmentImportCanceled =>
      _vi ? 'Đã hủy nhập tài liệu.' : 'Document import canceled.';
  String get attachmentExported =>
      _vi ? 'Đã xuất tài liệu thành công.' : 'Document exported successfully.';
  String get attachmentExportFailed =>
      _vi ? 'Không thể xuất tài liệu.' : 'Unable to export document.';
  String get exportCanceled =>
      _vi ? 'Đã hủy xuất tài liệu.' : 'Document export canceled.';
  String get processing => _vi ? 'Đang xử lý…' : 'Processing…';
  String get exportingSnapshot =>
      _vi ? 'Đang chuẩn bị xuất bản sao lưu' : 'Preparing backup export';
  String get exportingSnapshotHint => _vi
      ? 'Đang đóng gói và nén dữ liệu mã hóa, sau đó mở hộp thoại lưu tệp…'
      : 'Packaging and compressing encrypted data, then opening the save dialog…';
  String attachmentProgress(String name, int current, int total) => _vi
      ? 'Đang mã hóa: $name\nTài liệu $current/$total'
      : 'Encrypting: $name\nDocument $current of $total';
  String get importingBackup =>
      _vi ? 'Đang nhập bản sao lưu' : 'Importing backup';
  String get importingBackupHint => _vi
      ? 'Đang giải nén, đọc, kiểm tra và khôi phục dữ liệu mã hóa…'
      : 'Decompressing, reading, validating, and restoring encrypted data…';
  String get transferLimits => _vi ? 'Giới hạn tệp' : 'File limits';
  String get transferLimitsHint =>
      _vi ? 'Tùy chỉnh theo khả năng thiết bị' : 'Customize for this device';
  String get transferLimitsRisk => _vi
      ? 'Giới hạn tối đa là mức trần an toàn của ứng dụng, không phải cam kết thiết bị sẽ đủ RAM hoặc dung lượng. Tăng giới hạn có thể làm máy chậm, hết bộ nhớ, treo hoặc đóng ứng dụng; hãy chọn theo cấu hình thiết bị. Nếu gặp lỗi, hãy giảm giới hạn và xuất tài liệu để xử lý bên ngoài.'
      : 'These maximums are app safety caps, not a guarantee that the device has enough RAM or storage. Higher limits may slow the device, exhaust memory, freeze, or close the app; choose values for your device. If an operation fails, lower the limit or export the document for external processing.';
  String get transferLimitsCapHint => _vi
      ? 'Các thanh trượt đã bị giới hạn bởi mức trần an toàn của ứng dụng.'
      : 'Sliders are capped by the app safety limits.';
  String get balancedPreset => _vi ? 'Cân bằng' : 'Balanced';
  String get performancePreset => _vi ? 'Thiết bị mạnh' : 'Performance';
  String get economyPreset => _vi ? 'Tiết kiệm bộ nhớ' : 'Memory saver';
  String get resetDefaults => _vi ? 'Khôi phục mặc định' : 'Reset defaults';
  String get importLimit => _vi ? 'Import' : 'Import';
  String get textLimit => _vi ? 'Văn bản' : 'Text preview';
  String get imageLimit => _vi ? 'Ảnh' : 'Image preview';
  String get officeLimit => _vi ? 'Office' : 'Office preview';
  String get pdfLimit => 'PDF';
  String get archiveLimit => _vi ? 'Tệp nén' : 'Archive';
  String get archivePassword => _vi ? 'Mật khẩu file nén' : 'Archive password';
  String get archivePasswordHint => _vi
      ? 'Nhập mật khẩu để xem danh sách bên trong file nén.'
      : 'Enter the password to view this archive.';
  String get archivePasswordWrong => _vi
      ? 'Mật khẩu không đúng hoặc định dạng mã hóa chưa được hỗ trợ.'
      : 'The password is incorrect or this encryption format is unsupported.';
  String get archivePasswordCanceled => _vi
      ? 'Đã hủy xem file nén được bảo vệ.'
      : 'Password-protected archive preview canceled.';
  String get sortDocuments => _vi ? 'Sắp xếp tài liệu' : 'Sort documents';
  String get sortNameAsc => _vi ? 'Tên A–Z' : 'Name A–Z';
  String get sortNameDesc => _vi ? 'Tên Z–A' : 'Name Z–A';
  String get sortSizeAsc => _vi ? 'Kích thước nhỏ trước' : 'Smallest first';
  String get sortSizeDesc => _vi ? 'Kích thước lớn trước' : 'Largest first';
  String get sortOldest => _vi ? 'Cũ nhất trước' : 'Oldest first';
  String get sortNewest => _vi ? 'Mới nhất trước' : 'Newest first';
  String get sortType => _vi ? 'Theo loại tệp' : 'By file type';
  String archiveSummary(int entries, int folders) => _vi
      ? '$entries mục · $folders thư mục · đã kiểm tra an toàn'
      : '$entries entries · $folders folders · security checked';
  String archiveNodeSummary(int files, int folders) =>
      _vi ? '$files tệp · $folders thư mục' : '$files files · $folders folders';
  String get archiveSafe => _vi ? 'đã kiểm tra an toàn' : 'security checked';
  String get exportLimit => _vi ? 'Xuất tệp' : 'Export';
  String get imagePixels => _vi ? 'Độ phân giải ảnh' : 'Image decode';
  String get enable => _vi ? 'Bật' : 'Enable';
  String get advancedSecurity => _vi ? 'Bảo mật nâng cao' : 'Advanced security';
  String get advancedSecurityHint => _vi
      ? 'Thêm các bước xác thực và quy trình khôi phục chặt chẽ hơn.'
      : 'Adds stricter authentication and recovery procedures.';
  String get advancedSecurityTitle =>
      _vi ? 'Bật bảo mật nâng cao?' : 'Enable Advanced Security?';
  String get advancedSecurityWarning => _vi
      ? 'Chế độ này yêu cầu nhiều bước hơn. Nếu mất master password, TOTP và mã khôi phục snapshot, dữ liệu có thể không thể khôi phục. Hãy chỉ bật khi bạn hiểu rõ quy trình.'
      : 'This mode requires extra steps. If you lose the master password, TOTP and snapshot recovery material, data may be unrecoverable. Enable it only if you understand the process.';
  String get advancedSecurityAccepted => _vi
      ? 'Tôi hiểu và chấp nhận quy trình khôi phục chặt chẽ.'
      : 'I understand and accept the stricter recovery process.';
  String get advancedSecurityRequiresTotp => _vi
      ? 'Hãy bật xác thực hai bước trước khi bật bảo mật nâng cao.'
      : 'Enable two-step verification before enabling Advanced Security.';
  String get advancedSecurityReauthHint => _vi
      ? 'Nhập lại mật khẩu chính và mã Authenticator để xác nhận thay đổi bảo mật.'
      : 'Re-enter the master password and Authenticator code to confirm this security change.';
  String get advancedSecurityDisableFirst => _vi
      ? 'Hãy tắt bảo mật nâng cao trước khi tắt xác thực hai bước.'
      : 'Disable Advanced Security before disabling two-step verification.';
  String get snapshotBundlePasswordTitle =>
      _vi ? 'Mật khẩu file ZIP (tùy chọn)' : 'ZIP file password (optional)';
  String get snapshotBundlePasswordHint => _vi
      ? 'Để trống nếu file ZIP không đặt mật khẩu. Mật khẩu này chỉ bảo vệ lớp đóng gói ZIP.'
      : 'Leave empty if the ZIP is not password-protected. This password protects only the ZIP container.';
  String get snapshotBundlePasswordRequired => _vi
      ? 'Nhập mật khẩu ZIP để mở gói bản sao lưu.'
      : 'Enter the ZIP password to open this backup bundle.';
  String get snapshotBundlePasswordInvalid => _vi
      ? 'Không thể mở file ZIP. Mật khẩu có thể không đúng hoặc file bị hỏng.'
      : 'Unable to open the ZIP. The password may be wrong or the file may be damaged.';
  String get snapshotBundlePasswordConfirm =>
      _vi ? 'Nhập lại mật khẩu ZIP' : 'Confirm ZIP password';
  String get snapshotBundlePasswordMismatch => _vi
      ? 'Hai mật khẩu ZIP không trùng khớp.'
      : 'The ZIP passwords do not match.';
  String get protectSnapshotZip =>
      _vi ? 'Đặt mật khẩu cho file ZIP' : 'Protect ZIP with a password';
  String get snapshotBundleCreated =>
      _vi ? 'Đã tạo gói bản sao lưu ZIP.' : 'Backup ZIP bundle created.';
  String get snapshotMasterPasswordInvalid => _vi
      ? 'Mật khẩu chính không đúng. Hãy kiểm tra lại trước khi tiếp tục.'
      : 'The master password is incorrect. Check it before continuing.';
  String get snapshotMasterPasswordVerified =>
      _vi ? 'Mật khẩu chính đã được xác nhận.' : 'Master password verified.';
  String get twoStepRetryHint => _vi
      ? 'Mã TOTP sai hoặc đã hết hạn. Hãy nhập mã mới.'
      : 'The TOTP code is invalid or expired. Enter a new code.';
  String get exportSelectedAttachments =>
      _vi ? 'Xuất tài liệu đã chọn' : 'Export selected documents';
  String get selectedAttachmentsExported => _vi
      ? 'Đã xuất các tài liệu đã chọn thành file ZIP.'
      : 'Selected documents exported as a ZIP file.';
  String get selectedAttachmentsExportFailed => _vi
      ? 'Không thể xuất các tài liệu đã chọn.'
      : 'Unable to export selected documents.';
  String get selectedAttachmentsExportCanceled =>
      _vi ? 'Đã hủy xuất tài liệu.' : 'Document export canceled.';
  String get snapshot => _vi ? 'Sao lưu két sắt' : 'Vault backup';
  String get exportSnapshot => _vi ? 'Xuất bản sao lưu' : 'Export backup';
  String get importSnapshot => _vi ? 'Nhập bản sao lưu' : 'Import backup';
  String get recoveryCodeForBackup => _vi
      ? 'Nhập một mã dự phòng để khôi phục sau khi cài lại ứng dụng'
      : 'Enter one recovery code for restore after reinstall';
  String get snapshotPassword =>
      _vi ? 'Mật khẩu của bản sao lưu' : 'Backup master password';
  String snapshotPasswordPrompt(String name) =>
      _vi ? 'Mật khẩu bản sao lưu\nTệp: $name' : 'Backup password\nFile: $name';
  String snapshotPasswordOrInvalidFile(String name) => _vi
      ? 'Mật khẩu sai hoặc tệp không phải bản sao lưu hợp lệ: $name'
      : 'Wrong password or not a valid vault backup: $name';
  String snapshotInvalidFile(String name) => _vi
      ? 'Tệp không phải bản sao lưu hợp lệ: $name'
      : 'Not a valid vault backup: $name';
  String get snapshotExported =>
      _vi ? 'Đã xuất bản sao lưu mã hóa.' : 'Encrypted backup exported.';
  String get snapshotRecoveryTitle => _vi
      ? 'Mã khôi phục snapshot nâng cao'
      : 'Advanced snapshot recovery code';
  String get snapshotRecoveryHint => _vi
      ? 'Mã này chỉ dùng cho đúng snapshot này. Hãy lưu ngay; nếu mất mã, snapshot không thể khôi phục.'
      : 'This code belongs only to this snapshot. Save it now; without it, the snapshot cannot be restored.';
  String get snapshotRecoveryAvailable => _vi
      ? 'Mã khôi phục snapshot hiện có: Có'
      : 'Snapshot recovery code currently available: Yes';
  String get snapshotRecoveryMissing => _vi
      ? 'Không có mã khôi phục snapshot. Không thể tiếp tục khôi phục.'
      : 'Snapshot recovery code is not available. Restore cannot continue.';
  String get snapshotRecoveryCodeCopied => _vi
      ? 'Đã sao chép mã khôi phục snapshot.'
      : 'Snapshot recovery code copied.';
  String get exportSnapshotRecoveryCode =>
      _vi ? 'Xuất mã khôi phục snapshot' : 'Export snapshot recovery code';
  String snapshotRecoveryFileName([DateTime? timestamp]) {
    final value = (timestamp ?? DateTime.now()).toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return 'emblem-vault-advanced-recovery-${value.year}-${two(value.month)}-'
        '${two(value.day)}_${two(value.hour)}-${two(value.minute)}-${two(value.second)}.txt';
  }

  String get snapshotRecoveryExported => _vi
      ? 'Đã xuất mã khôi phục snapshot.'
      : 'Snapshot recovery code exported.';
  String get snapshotRecoveryExportCanceled => _vi
      ? 'Đã hủy xuất mã khôi phục snapshot.'
      : 'Snapshot recovery-code export canceled.';
  String get snapshotRecoveryExportFailed => _vi
      ? 'Không thể xuất mã khôi phục snapshot.'
      : 'Unable to export snapshot recovery code.';
  String snapshotRecoveryPrompt(String name) => _vi
      ? 'Nhập mã khôi phục riêng của snapshot\nTệp: $name'
      : 'Enter this snapshot’s dedicated recovery code\nFile: $name';
  String get snapshotRecoveryInputHint => _vi
      ? 'Mã khôi phục snapshot hiện có: Có'
      : 'Snapshot recovery code currently available: Yes';
  String get snapshotRestored => _vi
      ? 'Đã khôi phục. Hãy mở khóa bằng mật khẩu của bản sao lưu.'
      : 'Backup restored. Unlock with the backup password.';
  String get snapshotFailed =>
      _vi ? 'Không thể xử lý bản sao lưu.' : 'Unable to process backup.';
  String get snapshotFailureDialogTitle =>
      _vi ? 'Chi tiết lỗi bản sao lưu' : 'Backup error details';
  String get snapshotFailureDialogClose => _vi ? 'Đóng' : 'Close';
  String snapshotFailureStage(String stage) =>
      _vi ? 'Giai đoạn: $stage' : 'Stage: $stage';
  String snapshotFailureDetails(Object error) => _vi
      ? 'Không thể xử lý bản sao lưu: $error'
      : 'Unable to process backup: $error';
  String get snapshotExportCanceled =>
      _vi ? 'Đã hủy xuất bản sao lưu.' : 'Backup export canceled.';
  String get updateAvailable => _vi ? 'Có phiên bản mới' : 'Update available';
  String get updateNow => _vi ? 'Xem cập nhật' : 'View update';
  String get checkUpdates => _vi ? 'Kiểm tra cập nhật' : 'Check for updates';
  String get checkUpdatesHint => _vi
      ? 'Kiểm tra phiên bản mới và thông tin phát hành'
      : 'Check for new versions and release information';
  String get checkingUpdates =>
      _vi ? 'Đang kiểm tra cập nhật…' : 'Checking for updates…';
  String get noUpdates => _vi
      ? 'Bạn đang dùng phiên bản mới nhất.'
      : 'You are using the latest version.';
  String versionInfo(String version, String build) =>
      _vi ? 'Phiên bản $version ($build)' : 'Version $version ($build)';
  String get helpVaultDescription => _vi
      ? 'Tạo hoặc mở khóa két sắt bằng mật khẩu chính. Hãy lưu một bản sao lưu snapshot mã hóa.'
      : 'Create or unlock your vault with a master password. Keep a backup of your encrypted snapshot.';
  String get helpPasswordsDescription => _vi
      ? 'Thêm mục mật khẩu, tạo mật khẩu mạnh, sao chép tạm thời, tìm kiếm, yêu thích, chỉnh sửa và xóa.'
      : 'Add password entries, generate strong passwords, copy them temporarily, search, favorite, edit, and delete.';
  String get helpDocumentsDescription => _vi
      ? 'Đính kèm một hoặc nhiều tài liệu vào một mục. Hỗ trợ xem trước văn bản, ảnh, PDF, tệp nén và Office cơ bản.'
      : 'Attach one or more documents to an item. Text, images, PDF, archive, and basic Office previews are supported.';
  String get helpBiometricDescription => _vi
      ? 'Chỉ bật sinh trắc học sau khi đã mở khóa két sắt. Mật khẩu chính không bao giờ được lưu.'
      : 'Enable biometric unlock only after your vault is unlocked. The master password is never stored.';
  String get helpSettingsDescription => _vi
      ? 'Thay đổi ngôn ngữ, giao diện, thời gian tự động khóa, giới hạn tệp, mật khẩu chính, xác thực hai bước và bản sao lưu mã hóa.'
      : 'Change language, theme, auto-lock duration, transfer limits, master password, two-step verification, and encrypted backups.';
  String get aboutDescription => _vi
      ? 'Emblem Vault là ứng dụng két sắt miễn phí, ưu tiên cục bộ cho mật khẩu và tài liệu. Dữ liệu mã hóa nằm trên thiết bị và bạn toàn quyền kiểm soát bản sao lưu.'
      : 'Emblem Vault is a free, local-first vault for passwords and documents. Your encrypted data stays on your device and you remain in control of backups.';
  List<String> get aboutFeatures => _vi
      ? const [
          'Mã hóa Argon2id + AES-256-GCM',
          'Tệp đính kèm mã hóa theo luồng',
          'Mở khóa sinh trắc học không lưu mật khẩu chính',
          'Giao diện tiếng Anh và tiếng Việt',
          'Giao diện sáng và tối',
        ]
      : const [
          'Argon2id + AES-256-GCM encryption',
          'Encrypted streaming attachments',
          'Biometric unlock without storing the master password',
          'English and Vietnamese interface',
          'Light and dark themes',
        ];
  String get help => _vi ? 'Trợ giúp' : 'Help';
  String get about => _vi ? 'Giới thiệu' : 'About';
  String get helpSubtitle =>
      _vi ? 'Hướng dẫn sử dụng Emblem Vault' : 'How to use Emblem Vault';
  String get aboutSubtitle => _vi
      ? 'Thông tin ứng dụng, phiên bản và tính năng'
      : 'App information, version, and features';
  String get emblemmodWebsite => 'GitHub: emblemmod';
  String get changeMasterPassword =>
      _vi ? 'Đổi mật khẩu chính' : 'Change master password';
  String get currentPassword => _vi ? 'Mật khẩu hiện tại' : 'Current password';
  String get newPassword => _vi ? 'Mật khẩu mới' : 'New password';
  String get confirmNewPassword =>
      _vi ? 'Xác nhận mật khẩu mới' : 'Confirm new password';
  String get passwordChanged => _vi
      ? 'Đã đổi mật khẩu và mã hóa lại dữ liệu.'
      : 'Password changed and data re-encrypted.';
  String get passwordChangeCanceled =>
      _vi ? 'Đã hủy đổi mật khẩu.' : 'Password change canceled.';
  String get passwordChangeFailed =>
      _vi ? 'Không thể đổi mật khẩu.' : 'Unable to change password.';
  String get changingPassword =>
      _vi ? 'Đang đổi mật khẩu' : 'Changing password';
  String get changingPasswordHint => _vi
      ? 'Đang mã hóa lại vault và tài liệu, vui lòng chờ…'
      : 'Re-encrypting the vault and documents, please wait…';
  String get passwordMismatch =>
      _vi ? 'Mật khẩu mới không trùng khớp.' : 'New passwords do not match.';
  String get preview => _vi ? 'Xem trước' : 'Preview';
  String get export => _vi ? 'Xuất tệp' : 'Export';
  String get editCsv => _vi ? 'Chỉnh sửa CSV' : 'Edit CSV';
  String get csvTableView => _vi ? 'Dạng bảng CSV' : 'CSV table view';
  String csvSummary(int rows, int columns, String delimiter, bool truncated) {
    final suffix = truncated ? (_vi ? ' · đã rút gọn' : ' · truncated') : '';
    return _vi
        ? '$rows dòng · $columns cột · dấu phân cách "$delimiter"$suffix'
        : '$rows rows · $columns columns · "$delimiter" delimiter$suffix';
  }

  String get csvEmpty =>
      _vi ? 'CSV không có dữ liệu.' : 'This CSV has no data.';
  String get noPreview => _vi
      ? 'Chưa hỗ trợ xem trước loại tệp này.'
      : 'Preview is not available for this file type yet.';
  String get previewUnsupportedType => _vi
      ? 'Định dạng này chưa được hỗ trợ xem trước. Bạn có thể xuất tệp để mở bằng ứng dụng chuyên dụng.'
      : 'This file type is not supported for preview yet. Export it to open in a dedicated app.';
  String get previewLimitExceeded => _vi
      ? 'Tệp vượt quá giới hạn xem trước của thiết bị. Hãy xuất tệp để mở bên ngoài.'
      : 'This file exceeds the device preview limit. Export it to open externally.';
  String get officePreviewFailed => _vi
      ? 'Không thể hiển thị Office này. File có thể dùng tính năng chưa được hỗ trợ hoặc bị hỏng; hãy xuất file để mở bằng Office chuyên dụng.'
      : 'This Office file could not be rendered. It may use an unsupported feature or be damaged; export it to open in a dedicated Office app.';
  String get legacyOfficePreviewFailed => _vi
      ? 'Không thể đọc nội dung Office cũ này. Định dạng legacy có thể bị mã hóa hoặc dùng cấu trúc chưa được hỗ trợ; hãy xuất tệp để mở bên ngoài.'
      : 'This legacy Office file could not be read. It may be encrypted or use an unsupported structure; export it to open externally.';
  String get legacyPptUnsupported => _vi
      ? 'Ứng dụng chưa hỗ trợ xem trực tiếp định dạng PPT cũ. Hãy xuất tệp và mở bằng PowerPoint, WPS hoặc LibreOffice.'
      : 'Legacy PPT preview is not supported. Export the file and open it with PowerPoint, WPS, or LibreOffice.';
  String get legacyOfficeBasicWarning => _vi
      ? 'Office legacy chỉ hiển thị nội dung cơ bản; bố cục gốc, hình ảnh và biểu đồ có thể không được giữ nguyên.'
      : 'Legacy Office shows basic content only; original layout, images, and charts are not preserved.';
  String get pdfPreviewFailed => _vi
      ? 'Không thể hiển thị PDF này. File có thể bị hỏng, có mật khẩu hoặc dùng tính năng chưa được hỗ trợ.'
      : 'This PDF could not be rendered. It may be damaged, password-protected, or use an unsupported feature.';
  String get imagePreviewFailed => _vi
      ? 'Không thể hiển thị ảnh này. Ảnh có thể bị hỏng hoặc dùng định dạng chưa được hỗ trợ; hãy xuất tệp để mở bên ngoài.'
      : 'This image could not be rendered. It may be damaged or use an unsupported format; export it to open externally.';
  String get confirm => _vi ? 'Xác nhận' : 'Confirm';
  String get generate => _vi ? 'Tạo' : 'Generate';
  String get copy => _vi ? 'Sao chép' : 'Copy';
  String get copied => _vi
      ? 'Đã sao chép; clipboard sẽ tự xóa sau 30 giây nếu chưa bị thay đổi.'
      : 'Copied; clipboard clears in 30 seconds if unchanged.';
  String get appearanceSection =>
      _vi ? 'Giao diện & Ngôn ngữ' : 'Appearance & Language';
  String get backupSection =>
      _vi ? 'Sao lưu & Truyền tệp' : 'Backup & Transfers';
  String get securitySection => _vi ? 'Bảo mật & Thông tin' : 'Security & Info';
  String get encryptionBadge => 'AES-256-GCM · Argon2id';
  String get presetLabel => _vi ? 'Cấu hình' : 'Preset';
  String get snapshotHint => _vi
      ? 'Xuất hoặc khôi phục bản sao lưu mã hóa (.evsn).'
      : 'Export or restore encrypted backups (.evsn).';
  String get biometricNotCompleted => _vi
      ? 'Chưa hoàn tất xác thực sinh trắc học.'
      : 'Biometric unlock was not completed.';
  String get unableToUnlock =>
      _vi ? 'Không thể mở khóa két sắt.' : 'Unable to unlock vault.';
  String get passwordsDoNotMatch =>
      _vi ? 'Mật khẩu xác nhận không trùng khớp.' : 'Passwords do not match.';
  String get cannotOpenWebsite => _vi
      ? 'Không thể mở trang GitHub của dự án.'
      : 'Could not open the project GitHub page.';
  String passwordCount(int count) => _vi ? '$count mục' : '$count items';
  String documentCount(int count) => _vi ? '$count tệp' : '$count files';
}

Future<void> _openWebsite(BuildContext context, AppText text) async {
  final uri = Uri.parse('https://github.com/emblemmod/EmblemVaultMobile');
  try {
    var launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      launched = await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
    if (!launched && context.mounted) {
      showOperationMessage(context, text.cannotOpenWebsite);
    }
  } catch (_) {
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.platformDefault);
      if (!launched && context.mounted) {
        showOperationMessage(context, text.cannotOpenWebsite);
      }
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.cannotOpenWebsite);
      }
    }
  }
}

class _PasswordPromptDialog extends StatefulWidget {
  const _PasswordPromptDialog({
    required this.title,
    required this.confirmLabel,
    required this.cancelLabel,
    this.validate,
  });

  final String title;
  final String confirmLabel;
  final String cancelLabel;
  final Future<String?> Function(String value)? validate;

  @override
  State<_PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<_PasswordPromptDialog> {
  final field = TextEditingController();
  String? error;
  bool validating = false;

  Future<void> submit() async {
    final value = field.text;
    if (value.isEmpty || validating) return;
    final validate = widget.validate;
    if (validate == null) {
      if (mounted) Navigator.pop(context, value);
      return;
    }
    setState(() {
      validating = true;
      error = null;
    });
    final validationError = await validate(value);
    if (!mounted) return;
    if (validationError != null) {
      setState(() {
        validating = false;
        error = validationError;
      });
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: field,
        obscureText: true,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => submit(),
        decoration: InputDecoration(errorText: error),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: validating ? null : submit,
          child: validating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _SnapshotBundlePasswordDialog extends StatefulWidget {
  const _SnapshotBundlePasswordDialog({required this.text});

  final AppText text;

  @override
  State<_SnapshotBundlePasswordDialog> createState() =>
      _SnapshotBundlePasswordDialogState();
}

class _SnapshotBundlePasswordDialogState
    extends State<_SnapshotBundlePasswordDialog> {
  final field = TextEditingController();
  final confirmation = TextEditingController();
  bool protect = false;

  @override
  void dispose() {
    field.dispose();
    confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mismatch =
        protect &&
        confirmation.text.isNotEmpty &&
        field.text != confirmation.text;
    final canConfirm =
        !protect ||
        (field.text.trim().isNotEmpty &&
            confirmation.text.trim().isNotEmpty &&
            !mismatch);
    return AlertDialog(
      title: Text(widget.text.snapshotBundlePasswordTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.text.snapshotBundlePasswordHint),
          const SizedBox(height: 12),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: protect,
            onChanged: (value) => setState(() => protect = value ?? false),
            title: Text(widget.text.protectSnapshotZip),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          if (protect) ...[
            TextField(
              controller: field,
              obscureText: true,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: widget.text.snapshotBundlePasswordTitle,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: confirmation,
              obscureText: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: widget.text.snapshotBundlePasswordConfirm,
                errorText: mismatch
                    ? widget.text.snapshotBundlePasswordMismatch
                    : null,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: canConfirm
              ? () => Navigator.pop(context, protect ? field.text : '')
              : null,
          child: Text(widget.text.save),
        ),
      ],
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog({required this.text});

  final AppText text;

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirm = TextEditingController();

  @override
  void dispose() {
    current.dispose();
    next.dispose();
    confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.changeMasterPassword),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: current,
            obscureText: true,
            decoration: InputDecoration(labelText: widget.text.currentPassword),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: next,
            obscureText: true,
            decoration: InputDecoration(labelText: widget.text.newPassword),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: confirm,
            obscureText: true,
            decoration: InputDecoration(
              labelText: widget.text.confirmNewPassword,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, [current.text, next.text, confirm.text]),
          child: Text(widget.text.save),
        ),
      ],
    );
  }
}

class _BrandShieldBadge extends StatelessWidget {
  const _BrandShieldBadge({this.size = 76, this.iconSize = 40});

  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final palette = VaultPalette.of(context);
    final radius = size * 0.3;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: palette.brandGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: palette.heroShadow,
            blurRadius: size * 0.28,
            offset: Offset(0, size * 0.1),
          ),
        ],
      ),
      child: Icon(Icons.shield_rounded, size: iconSize, color: Colors.white),
    );
  }
}

class _SettingsIconBadge extends StatelessWidget {
  const _SettingsIconBadge({
    required this.icon,
    required this.color,
    this.size = 38,
    this.iconSize = 20,
  });

  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Icon(icon, color: color, size: iconSize),
    );
  }
}

({IconData icon, Color color}) _attachmentVisual(
  String name,
  BuildContext context,
) {
  final lower = name.toLowerCase();
  final palette = VaultPalette.of(context);
  final scheme = Theme.of(context).colorScheme;
  if (lower.endsWith('.pdf')) {
    return (icon: Icons.picture_as_pdf_rounded, color: palette.pdfColor);
  }
  if (['.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp'].any(lower.endsWith)) {
    return (icon: Icons.image_rounded, color: palette.imageColor);
  }
  if (['.zip', '.tar', '.tgz', '.gz', '.bz2'].any(lower.endsWith)) {
    return (icon: Icons.folder_zip_rounded, color: palette.archiveColor);
  }
  if ([
    '.docx',
    '.xlsx',
    '.pptx',
    '.txt',
    '.md',
    '.csv',
    '.json',
  ].any(lower.endsWith)) {
    return (icon: Icons.description_rounded, color: palette.docColor);
  }
  return (icon: Icons.insert_drive_file_rounded, color: scheme.primary);
}

class EmblemVaultApp extends StatefulWidget {
  EmblemVaultApp({
    super.key,
    VaultStorage? storage,
    VaultCore? core,
    this.biometric,
    this.totp,
    this.attachments,
    this.limits = TransferLimits.defaults,
    this.onLimitsChanged,
    this.initialLanguage = AppLanguage.vietnamese,
    this.initialThemeMode = ThemeMode.light,
    this.initialAutoLockPolicy = const AutoLockPolicy(),
    this.initialSearchOptions = const AdvancedSearchOptions(),
    this.initialAdvancedSecurity = false,
    this.onAutoLockPolicyChanged,
    this.onAdvancedSecurityChanged,
    this.onSearchOptionsChanged,
    this.onLanguageChanged,
    this.onThemeModeChanged,
    this.onSnapshotSettingsRestored,
  }) : storage = storage ?? MemoryVaultStorage(),
       core = core ?? const VaultCore();

  final VaultStorage storage;
  final VaultCore core;
  final BiometricUnlockService? biometric;
  final TotpAuthService? totp;
  final AttachmentStorage? attachments;
  final TransferLimits limits;
  final ValueChanged<TransferLimits>? onLimitsChanged;
  final AppLanguage initialLanguage;
  final ThemeMode initialThemeMode;
  final AutoLockPolicy initialAutoLockPolicy;
  final AdvancedSearchOptions initialSearchOptions;
  final bool initialAdvancedSecurity;
  final ValueChanged<AutoLockPolicy>? onAutoLockPolicyChanged;
  final ValueChanged<AdvancedSearchOptions>? onSearchOptionsChanged;
  final ValueChanged<AppLanguage>? onLanguageChanged;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
  final ValueChanged<bool>? onAdvancedSecurityChanged;
  final ValueChanged<VaultSnapshotSettings>? onSnapshotSettingsRestored;

  @override
  State<EmblemVaultApp> createState() => _EmblemVaultAppState();
}

class _EmblemVaultAppState extends State<EmblemVaultApp>
    with WidgetsBindingObserver {
  late final VaultController controller;
  AppLanguage language = AppLanguage.english;
  ThemeMode themeMode = ThemeMode.light;
  late TransferLimits limits;
  late AutoLockPolicy autoLockPolicy;
  late AdvancedSearchOptions searchOptions;
  bool advancedSecurity = false;
  Timer? autoLockTimer;
  DateTime? _backgroundedAt;
  DateTime _lastActivityAt = DateTime.now();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final UpdateService _updateService = UpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    limits = widget.limits;
    autoLockPolicy = widget.initialAutoLockPolicy;
    searchOptions = widget.initialSearchOptions;
    advancedSecurity = widget.initialAdvancedSecurity;
    language = widget.initialLanguage;
    themeMode = widget.initialThemeMode;
    controller = VaultController(
      storage: widget.storage,
      core: widget.core,
      biometric: widget.biometric,
      totp: widget.totp,
      attachments: widget.attachments,
    );
    controller.addListener(_handleControllerChange);
    operationGuard.addListener(_handleOperationGuardChange);
    controller.initialize();
    _checkForUpdates();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _backgroundedAt ??= DateTime.now();
      _scheduleAutoLockTimer();
    } else if (state == AppLifecycleState.resumed) {
      autoLockTimer?.cancel();
      autoLockTimer = null;
      final backgroundedAt = _backgroundedAt;
      _backgroundedAt = null;
      final now = DateTime.now();
      if (!operationGuard.isActive &&
          ((backgroundedAt != null &&
                  now.difference(backgroundedAt) >= autoLockPolicy.duration) ||
              now.difference(_lastActivityAt) >= autoLockPolicy.duration)) {
        controller.lock();
      } else {
        _scheduleAutoLockTimer();
      }
    }
  }

  void _handleControllerChange() {
    if (controller.isUnlocked) {
      _lastActivityAt = DateTime.now();
      _scheduleAutoLockTimer();
    } else {
      autoLockTimer?.cancel();
      autoLockTimer = null;
    }
  }

  void _handleOperationGuardChange() {
    if (operationGuard.isActive) {
      autoLockTimer?.cancel();
      autoLockTimer = null;
    } else if (controller.isUnlocked) {
      _lastActivityAt = DateTime.now();
      _scheduleAutoLockTimer();
    }
  }

  void _recordActivity() {
    if (!controller.isUnlocked) return;
    _lastActivityAt = DateTime.now();
    _scheduleAutoLockTimer();
  }

  void _scheduleAutoLockTimer() {
    if (!controller.isUnlocked || operationGuard.isActive) return;
    autoLockTimer?.cancel();
    final elapsed = DateTime.now().difference(_lastActivityAt);
    final remaining = autoLockPolicy.duration - elapsed;
    autoLockTimer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      if (controller.isUnlocked && !operationGuard.isActive) controller.lock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    autoLockTimer?.cancel();
    controller.removeListener(_handleControllerChange);
    operationGuard.removeListener(_handleOperationGuardChange);
    controller.dispose();
    clipboardGuard.dispose();
    super.dispose();
  }

  void updateLanguage(AppLanguage value) {
    setState(() => language = value);
    widget.onLanguageChanged?.call(value);
  }

  void updateThemeMode(ThemeMode value) {
    setState(() => themeMode = value);
    widget.onThemeModeChanged?.call(value);
  }

  void updateLimits(TransferLimits value) {
    setState(() => limits = value.clamped());
    widget.onLimitsChanged?.call(limits);
  }

  void updateAutoLockPolicy(AutoLockPolicy value) {
    setState(() => autoLockPolicy = value);
    widget.onAutoLockPolicyChanged?.call(autoLockPolicy);
    _scheduleAutoLockTimer();
  }

  void updateAdvancedSecurity(bool value) {
    setState(() => advancedSecurity = value);
    widget.onAdvancedSecurityChanged?.call(value);
  }

  void updateSearchOptions(AdvancedSearchOptions value) {
    setState(() => searchOptions = value);
    widget.onSearchOptionsChanged?.call(value);
  }

  void _restoreSnapshotSettings(VaultSnapshotSettings value) {
    setState(() {
      language = value.preferences.languageCode == 'en'
          ? AppLanguage.english
          : AppLanguage.vietnamese;
      themeMode = value.preferences.themeMode == 'dark'
          ? ThemeMode.dark
          : ThemeMode.light;
      limits = value.limits;
      autoLockPolicy = value.autoLockPolicy;
      advancedSecurity = value.preferences.advancedSecurityEnabled;
      searchOptions = AdvancedSearchOptions(
        passwords: value.preferences.searchPasswords,
        attachments: value.preferences.searchAttachments,
        content: value.preferences.searchContent,
        notes: value.preferences.searchNotes,
        favoritesOnly: value.preferences.searchFavoritesOnly,
      );
    });
    widget.onSnapshotSettingsRestored?.call(value);
  }

  Future<void> _checkForUpdates({bool showLatest = false}) async {
    final info = await _updateService.check();
    if (!mounted) return;
    if (info == null) {
      if (showLatest) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _messengerKey.currentState?.showSnackBar(
            SnackBar(content: Text(AppText(language).noUpdates)),
          );
        });
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final messenger = _messengerKey.currentState;
      if (messenger == null) return;
      messenger.clearMaterialBanners();
      messenger.showMaterialBanner(
        MaterialBanner(
          content: Text(
            '${AppText(language).updateAvailable}: ${info.version}',
          ),
          leading: const Icon(Icons.system_update_rounded),
          actions: [
            TextButton(
              onPressed: () => _updateService.open(info),
              child: Text(AppText(language).updateNow),
            ),
            TextButton(
              onPressed: () => messenger.hideCurrentMaterialBanner(),
              child: Text(AppText(language).cancel),
            ),
          ],
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = AppText(language);
    return MaterialApp(
      scaffoldMessengerKey: _messengerKey,
      title: text.appName,
      debugShowCheckedModeBanner: false,
      locale: Locale(language == AppLanguage.vietnamese ? 'vi' : 'en'),
      supportedLocales: const [Locale('en'), Locale('vi')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      themeMode: themeMode,
      theme: buildVaultTheme(Brightness.light),
      darkTheme: buildVaultTheme(Brightness.dark),
      home: Listener(
        onPointerDown: (_) => _recordActivity(),
        child: VaultRoot(
          controller: controller,
          text: text,
          language: language,
          themeMode: themeMode,
          limits: limits,
          autoLockPolicy: autoLockPolicy,
          searchOptions: searchOptions,
          onSearchOptionsChanged: updateSearchOptions,
          onLanguageChanged: updateLanguage,
          onThemeChanged: updateThemeMode,
          onLimitsChanged: updateLimits,
          onAutoLockPolicyChanged: updateAutoLockPolicy,
          advancedSecurity: advancedSecurity,
          onAdvancedSecurityChanged: updateAdvancedSecurity,
          onSnapshotSettingsRestored: _restoreSnapshotSettings,
        ),
      ),
    );
  }
}

class VaultRoot extends StatelessWidget {
  const VaultRoot({
    super.key,
    required this.controller,
    required this.text,
    required this.language,
    required this.themeMode,
    required this.limits,
    required this.autoLockPolicy,
    required this.searchOptions,
    required this.onSearchOptionsChanged,
    required this.onLanguageChanged,
    required this.onThemeChanged,
    required this.onLimitsChanged,
    required this.onAutoLockPolicyChanged,
    required this.advancedSecurity,
    required this.onAdvancedSecurityChanged,
    required this.onSnapshotSettingsRestored,
  });

  final VaultController controller;
  final AppText text;
  final AppLanguage language;
  final ThemeMode themeMode;
  final TransferLimits limits;
  final AutoLockPolicy autoLockPolicy;
  final AdvancedSearchOptions searchOptions;
  final ValueChanged<AdvancedSearchOptions> onSearchOptionsChanged;
  final ValueChanged<AppLanguage> onLanguageChanged;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<TransferLimits> onLimitsChanged;
  final ValueChanged<AutoLockPolicy> onAutoLockPolicyChanged;
  final bool advancedSecurity;
  final ValueChanged<bool> onAdvancedSecurityChanged;
  final ValueChanged<VaultSnapshotSettings> onSnapshotSettingsRestored;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.status == VaultControllerStatus.loading) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (!controller.isUnlocked) {
          return LockScreen(
            controller: controller,
            text: text,
            language: language,
            themeMode: themeMode,
            onLanguageChanged: onLanguageChanged,
            onThemeChanged: onThemeChanged,
            onSnapshotSettingsRestored: onSnapshotSettingsRestored,
            creating: controller.status == VaultControllerStatus.needsCreation,
          );
        }
        return VaultHome(
          controller: controller,
          text: text,
          language: language,
          themeMode: themeMode,
          limits: limits,
          autoLockPolicy: autoLockPolicy,
          searchOptions: searchOptions,
          onSearchOptionsChanged: onSearchOptionsChanged,
          onLanguageChanged: onLanguageChanged,
          onThemeChanged: onThemeChanged,
          onLimitsChanged: onLimitsChanged,
          onAutoLockPolicyChanged: onAutoLockPolicyChanged,
          advancedSecurity: advancedSecurity,
          onAdvancedSecurityChanged: onAdvancedSecurityChanged,
          onSnapshotSettingsRestored: onSnapshotSettingsRestored,
        );
      },
    );
  }
}

class LockScreen extends StatefulWidget {
  const LockScreen({
    super.key,
    required this.controller,
    required this.text,
    required this.language,
    required this.themeMode,
    required this.onLanguageChanged,
    required this.onThemeChanged,
    required this.onSnapshotSettingsRestored,
    required this.creating,
  });

  final VaultController controller;
  final AppText text;
  final AppLanguage language;
  final ThemeMode themeMode;
  final ValueChanged<AppLanguage> onLanguageChanged;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<VaultSnapshotSettings> onSnapshotSettingsRestored;
  final bool creating;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final password = TextEditingController();
  final confirm = TextEditingController();
  bool busy = false;
  bool biometricAvailable = false;
  bool totpEnabled = false;
  bool obscurePassword = true;
  bool obscureConfirm = true;
  String? error;

  @override
  void initState() {
    super.initState();
    Future.wait([
      widget.controller.biometricAvailable,
      widget.controller.biometricEnabled,
      widget.controller.totpEnabled,
    ]).then((values) {
      if (mounted) {
        setState(() {
          biometricAvailable = values[0] && values[1];
          totpEnabled = values[2];
        });
      }
    });
  }

  @override
  void dispose() {
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> requireRecoveryRenewal() async {
    while (widget.controller.recoveryRenewalRequired && mounted) {
      try {
        final codes = await widget.controller.renewRecoveryCodesAfterUnlock();
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _RecoveryCodesDialog(
            text: widget.text,
            codes: codes,
            titleOverride: widget.text.recoveryCodesAutoRenewed,
            hintOverride: widget.text.recoveryCodesAutoRenewedHint,
          ),
        );
        return;
      } catch (_) {
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => AlertDialog(
            title: Text(widget.text.recoveryCodesAutoRenewed),
            content: Text(widget.text.recoveryRenewalFailed),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: Text(widget.text.regenerateRecoveryCodes),
              ),
            ],
          ),
        );
      }
    }
  }

  Future<String?> _promptUnlockTotpCode() {
    return showDialog<String>(
      context: context,
      builder: (_) => _TotpCodeDialog(
        text: widget.text,
        title: widget.text.twoStepAuth,
        helperText: widget.text.twoStepUnlockHint,
        confirmLabel: widget.text.unlock,
      ),
    );
  }

  Future<void> biometricSubmit() async {
    setState(() {
      busy = true;
      error = null;
    });
    final requiresTotp = totpEnabled || await widget.controller.totpEnabled;
    if (!requiresTotp) {
      final unlocked = await widget.controller.unlockBiometrically();
      if (unlocked && mounted) await requireRecoveryRenewal();
      if (!unlocked && mounted) {
        setState(() => error = widget.text.biometricNotCompleted);
      }
      if (mounted) setState(() => busy = false);
      return;
    }

    final key = await widget.controller.authenticateBiometricKey();
    if (key == null) {
      if (mounted) {
        setState(() {
          error = widget.text.biometricNotCompleted;
          busy = false;
        });
      }
      return;
    }
    var handedOff = false;
    try {
      if (!mounted) return;
      setState(() => busy = false);
      final code = await _promptUnlockTotpCode();
      if (code == null || code.isEmpty || !mounted) return;
      setState(() => busy = true);
      handedOff = true;
      final unlocked = await widget.controller.unlockWithBiometricKey(
        key,
        totpCode: code,
      );
      if (unlocked && mounted) {
        await requireRecoveryRenewal();
      } else if (!unlocked && mounted) {
        setState(() => error = widget.text.twoStepFailed);
      }
    } finally {
      if (!handedOff) key.fillRange(0, key.length, 0);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> submit() async {
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.creating && password.text != confirm.text) {
        throw VaultException(widget.text.passwordsDoNotMatch);
      }
      if (widget.creating) {
        await widget.controller.create(password.text);
      } else {
        final requiresTotp = totpEnabled || await widget.controller.totpEnabled;
        if (!requiresTotp) {
          await widget.controller.unlock(password.text);
          if (mounted) await requireRecoveryRenewal();
        } else {
          await widget.controller.verifyMasterPassword(password.text);
          if (!mounted) return;
          setState(() => busy = false);
          final code = await _promptUnlockTotpCode();
          if (code == null || code.isEmpty || !mounted) return;
          setState(() => busy = true);
          await widget.controller.unlock(password.text, totpCode: code);
          if (mounted) await requireRecoveryRenewal();
        }
      }
    } catch (exception) {
      if (mounted) {
        final message = exception is VaultException
            ? switch (exception.message) {
                'Invalid two-step verification code' ||
                'Two-step verification is required' =>
                  widget.text.twoStepFailed,
                'Unable to unlock vault' => widget.text.unableToUnlock,
                _ => exception.message,
              }
            : widget.text.unableToUnlock;
        setState(() => error = message);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> importBackup() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    PlatformFile? selectedFile;
    var stage = 'file picker';
    try {
      selectedFile = await FilePicker.pickFile(type: FileType.any);
      if (selectedFile == null) return;
      final file = selectedFile;
      if (!mounted) return;
      SnapshotImportPayload imported;
      stage = 'ZIP/EVSN read and decode';
      try {
        imported = await readSnapshotImportWithProgress(
          context,
          widget.text,
          file,
        );
      } on SnapshotBundlePasswordRequired {
        if (!mounted) return;
        final bundlePassword = await showDialog<String>(
          context: context,
          builder: (_) => _PasswordPromptDialog(
            title: widget.text.snapshotBundlePasswordRequired,
            confirmLabel: widget.text.unlock,
            cancelLabel: widget.text.cancel,
            validate: (value) async {
              try {
                await readSnapshotImportWithProgress(
                  context,
                  widget.text,
                  file,
                  bundlePassword: value,
                );
                return null;
              } catch (_) {
                return widget.text.snapshotBundlePasswordInvalid;
              }
            },
          ),
        );
        if (bundlePassword == null || !mounted) return;
        imported = await readSnapshotImportWithProgress(
          context,
          widget.text,
          file,
          bundlePassword: bundlePassword,
        );
      }
      final snapshotBytes = imported.snapshotBytes;
      final bundledRecoveryCode = imported.recoveryCode;
      stage = 'snapshot master password';
      if (!mounted) return;
      final backupPassword = await showDialog<String>(
        context: context,
        builder: (_) => _PasswordPromptDialog(
          title: widget.text.snapshotPasswordPrompt(file.name),
          confirmLabel: widget.text.unlock,
          cancelLabel: widget.text.cancel,
          validate: (value) async {
            try {
              await widget.controller.verifySnapshotMasterPassword(
                snapshotBytes,
                value,
              );
              return null;
            } catch (_) {
              return widget.text.snapshotMasterPasswordInvalid;
            }
          },
        ),
      );
      if (backupPassword == null || backupPassword.isEmpty) return;
      if (!mounted) return;
      final snapshot = await readSnapshotMetadata(snapshotBytes);
      try {
        await widget.controller.verifySnapshotMasterPassword(
          snapshotBytes,
          backupPassword,
        );
      } catch (_) {
        if (mounted) {
          setState(() => error = widget.text.snapshotMasterPasswordInvalid);
        }
        return;
      }
      String? recoveryCode = bundledRecoveryCode;
      stage = 'snapshot recovery metadata';
      if (snapshot.securityProfile == 'advanced' && recoveryCode == null) {
        if (!mounted) return;
        recoveryCode = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) =>
              _SnapshotRecoveryDialog(text: widget.text, fileName: file.name),
        );
        if (recoveryCode == null || recoveryCode.isEmpty) {
          if (mounted) {
            showOperationMessage(context, widget.text.snapshotRecoveryMissing);
          }
          return;
        }
      }
      final activeContext = context;
      if (!activeContext.mounted) return;
      stage = 'Authenticator code and restore';
      final restored = await restoreSnapshotWithTotpRetry(
        context: activeContext,
        text: widget.text,
        snapshot: snapshot,
        validateTotp: (value) async {
          final valid = await widget.controller.verifySnapshotTotpCode(
            snapshotBytes,
            backupPassword,
            value,
          );
          return valid ? null : widget.text.twoStepRetryHint;
        },
        restore: (totpCode) => widget.controller.restoreSnapshot(
          snapshotBytes,
          backupPassword,
          totpCode: totpCode,
          recoveryCode: recoveryCode,
          onSettingsRestored: widget.onSnapshotSettingsRestored,
        ),
      );
      if (mounted) {
        if (restored) {
          showOperationMessage(context, widget.text.snapshotRestored);
        } else {
          setState(
            () => error = widget.text.snapshotPasswordOrInvalidFile(file.name),
          );
        }
      }
    } catch (exception) {
      if (mounted) {
        await showSnapshotFailureDetails(
          context,
          widget.text,
          stage,
          exception,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _BrandShieldBadge(size: 32, iconSize: 18),
            const SizedBox(width: 10),
            Text(text.appName),
          ],
        ),
        actions: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.cardBorder),
            ),
            child: DropdownButton<AppLanguage>(
              value: widget.language,
              underline: const SizedBox.shrink(),
              isDense: true,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
              onChanged: (value) {
                if (value != null) widget.onLanguageChanged(value);
              },
              items: [
                DropdownMenuItem(
                  value: AppLanguage.vietnamese,
                  child: Text(text.vietnamese),
                ),
                DropdownMenuItem(
                  value: AppLanguage.english,
                  child: Text(text.english),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: widget.themeMode == ThemeMode.dark
                ? text.lightMode
                : text.darkMode,
            onPressed: () => widget.onThemeChanged(
              widget.themeMode == ThemeMode.dark
                  ? ThemeMode.light
                  : ThemeMode.dark,
            ),
            icon: Icon(
              widget.themeMode == ThemeMode.dark
                  ? Icons.light_mode_rounded
                  : Icons.dark_mode_outlined,
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      const _BrandShieldBadge(size: 78, iconSize: 40),
                      const SizedBox(height: 18),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: palette.securityContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          text.encryptionBadge,
                          style: TextStyle(
                            color: palette.onSecurityContainer,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        widget.creating ? text.createVault : text.unlockVault,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        text.lockSubtitle,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 24),
                      TextField(
                        controller: password,
                        obscureText: obscurePassword,
                        autofocus: true,
                        onSubmitted: (_) => submit(),
                        decoration: InputDecoration(
                          labelText: text.masterPassword,
                          hintText: widget.creating
                              ? text.passwordHint
                              : text.unlockPasswordHint,
                          prefixIcon: const Icon(Icons.lock_outline_rounded),
                          suffixIcon: IconButton(
                            onPressed: () => setState(
                              () => obscurePassword = !obscurePassword,
                            ),
                            icon: Icon(
                              obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      if (widget.creating) ...[
                        const SizedBox(height: 14),
                        TextField(
                          controller: confirm,
                          obscureText: obscureConfirm,
                          onSubmitted: (_) => submit(),
                          decoration: InputDecoration(
                            labelText: text.confirmPassword,
                            prefixIcon: const Icon(
                              Icons.check_circle_outline_rounded,
                            ),
                            suffixIcon: IconButton(
                              onPressed: () => setState(
                                () => obscureConfirm = !obscureConfirm,
                              ),
                              icon: Icon(
                                obscureConfirm
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (error != null)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(top: 14),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: scheme.error.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 18,
                                color: scheme.onErrorContainer,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  error!,
                                  style: TextStyle(
                                    color: scheme.onErrorContainer,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 22),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: busy ? null : submit,
                          icon: busy
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: scheme.onPrimary,
                                  ),
                                )
                              : Icon(
                                  widget.creating
                                      ? Icons.add
                                      : Icons.lock_open_rounded,
                                ),
                          label: Text(
                            widget.creating ? text.create : text.unlock,
                          ),
                        ),
                      ),
                      if (widget.creating) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: busy ? null : importBackup,
                            icon: const Icon(Icons.download_rounded),
                            label: Text(text.importSnapshot),
                          ),
                        ),
                      ],
                      if (!widget.creating && biometricAvailable) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: busy ? null : biometricSubmit,
                            icon: const Icon(Icons.fingerprint_rounded),
                            label: Text(text.useBiometric),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class VaultHome extends StatefulWidget {
  const VaultHome({
    super.key,
    required this.controller,
    required this.text,
    required this.language,
    required this.themeMode,
    required this.limits,
    required this.autoLockPolicy,
    required this.searchOptions,
    required this.onSearchOptionsChanged,
    required this.onLanguageChanged,
    required this.onThemeChanged,
    required this.onLimitsChanged,
    required this.onAutoLockPolicyChanged,
    required this.advancedSecurity,
    required this.onAdvancedSecurityChanged,
    required this.onSnapshotSettingsRestored,
  });

  final VaultController controller;
  final AppText text;
  final AppLanguage language;
  final ThemeMode themeMode;
  final TransferLimits limits;
  final AutoLockPolicy autoLockPolicy;
  final AdvancedSearchOptions searchOptions;
  final ValueChanged<AdvancedSearchOptions> onSearchOptionsChanged;
  final ValueChanged<AppLanguage> onLanguageChanged;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<TransferLimits> onLimitsChanged;
  final ValueChanged<AutoLockPolicy> onAutoLockPolicyChanged;
  final bool advancedSecurity;
  final ValueChanged<bool> onAdvancedSecurityChanged;
  final ValueChanged<VaultSnapshotSettings> onSnapshotSettingsRestored;

  @override
  State<VaultHome> createState() => _VaultHomeState();
}

class _VaultHomeState extends State<VaultHome> {
  int selected = 0;

  void updateSearchOptions(AdvancedSearchOptions value) {
    widget.onSearchOptionsChanged(value);
  }

  Future<void> addPassword() async {
    final item = await showPasswordEditor(context, text: widget.text);
    if (item != null) await widget.controller.add(item);
  }

  Future<void> openHelp() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => HelpPage(text: widget.text)));
  }

  Future<void> openAbout() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AboutPage(
          text: widget.text,
          onWebsite: () => _openWebsite(context, widget.text),
        ),
      ),
    );
  }

  PopupMenuItem<int> _menuItem(
    BuildContext context,
    int value,
    IconData icon,
    String label,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuItem<int>(
      value: value,
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          Icon(icon, size: 21, color: scheme.primary),
          const SizedBox(width: 14),
          Expanded(child: Text(label)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final palette = VaultPalette.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _BrandShieldBadge(size: 34, iconSize: 19),
            const SizedBox(width: 10),
            Text(text.appName),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: palette.cardBorder),
        ),
        actions: [
          PopupMenuButton<int>(
            tooltip: text.vault,
            icon: const Icon(Icons.apps_rounded),
            onSelected: (value) {
              if (value <= 4) {
                setState(() => selected = value);
              } else if (value == 5) {
                openHelp();
              } else {
                openAbout();
              }
            },
            itemBuilder: (context) => [
              _menuItem(context, 0, Icons.grid_view_rounded, text.dashboard),
              _menuItem(context, 1, Icons.key_rounded, text.passwords),
              _menuItem(context, 2, Icons.description_rounded, text.documents),
              _menuItem(context, 3, Icons.star_rounded, text.favorites),
              _menuItem(context, 4, Icons.settings_rounded, text.settings),
              const PopupMenuDivider(height: 12),
              _menuItem(context, 5, Icons.help_outline_rounded, text.help),
              _menuItem(context, 6, Icons.info_outline_rounded, text.about),
            ],
          ),
          IconButton(
            onPressed: () => requestManualLock(widget.controller),
            tooltip: text.lockVault,
            icon: const Icon(Icons.lock_outline_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: selected == 0
          ? OverviewPage(
              controller: widget.controller,
              text: text,
              limits: widget.limits,
              onAdd: addPassword,
              searchOptions: widget.searchOptions,
              onSearchOptionsChanged: updateSearchOptions,
            )
          : selected == 1
          ? PasswordListPage(
              controller: widget.controller,
              text: text,
              limits: widget.limits,
              searchOptions: widget.searchOptions,
              onSearchOptionsChanged: updateSearchOptions,
            )
          : selected == 2
          ? DocumentsPage(
              controller: widget.controller,
              text: text,
              limits: widget.limits,
              searchOptions: widget.searchOptions,
              onSearchOptionsChanged: updateSearchOptions,
            )
          : selected == 3
          ? FavoritesPage(
              controller: widget.controller,
              text: text,
              limits: widget.limits,
            )
          : SettingsPage(
              controller: widget.controller,
              text: text,
              language: widget.language,
              themeMode: widget.themeMode,
              limits: widget.limits,
              autoLockPolicy: widget.autoLockPolicy,
              onLanguageChanged: widget.onLanguageChanged,
              onThemeChanged: widget.onThemeChanged,
              onLimitsChanged: widget.onLimitsChanged,
              onAutoLockPolicyChanged: widget.onAutoLockPolicyChanged,
              advancedSecurity: widget.advancedSecurity,
              onAdvancedSecurityChanged: widget.onAdvancedSecurityChanged,
              onSnapshotSettingsRestored: widget.onSnapshotSettingsRestored,
            ),
      floatingActionButton: selected == 0 || selected == 1
          ? FloatingActionButton.extended(
              onPressed: addPassword,
              icon: const Icon(Icons.add),
              label: Text(text.addPassword),
            )
          : null,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: palette.cardBorder)),
        ),
        child: NavigationBar(
          selectedIndex: selected,
          onDestinationSelected: (value) => setState(() => selected = value),
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.grid_view_outlined),
              selectedIcon: const Icon(Icons.grid_view_rounded),
              label: text.dashboard,
            ),
            NavigationDestination(
              icon: const Icon(Icons.key_outlined),
              selectedIcon: const Icon(Icons.key_rounded),
              label: text.passwords,
            ),
            NavigationDestination(
              icon: const Icon(Icons.description_outlined),
              selectedIcon: const Icon(Icons.description_rounded),
              label: text.documents,
            ),
            NavigationDestination(
              icon: const Icon(Icons.star_outline_rounded),
              selectedIcon: const Icon(Icons.star_rounded),
              label: text.favorites,
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings_rounded),
              label: text.settings,
            ),
          ],
        ),
      ),
    );
  }
}

class OverviewPage extends StatefulWidget {
  const OverviewPage({
    super.key,
    required this.controller,
    required this.text,
    required this.limits,
    required this.onAdd,
    required this.searchOptions,
    required this.onSearchOptionsChanged,
  });

  final VaultController controller;
  final AppText text;
  final TransferLimits limits;
  final VoidCallback onAdd;
  final AdvancedSearchOptions searchOptions;
  final ValueChanged<AdvancedSearchOptions> onSearchOptionsChanged;

  @override
  State<OverviewPage> createState() => _OverviewPageState();
}

class _OverviewPageState extends State<OverviewPage> {
  final queryController = TextEditingController();
  String query = '';
  List<_SearchHit> deepHits = const [];
  bool deepSearching = false;
  int searchGeneration = 0;

  @override
  void dispose() {
    queryController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant OverviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchOptions != widget.searchOptions && query.isNotEmpty) {
      _runDeepSearch();
    }
  }

  Future<void> _runDeepSearch() async {
    final generation = ++searchGeneration;
    if (query.trim().isEmpty) {
      if (mounted) setState(() => deepHits = const []);
      return;
    }
    setState(() => deepSearching = true);
    final results = await _performAdvancedSearch(
      controller: widget.controller,
      query: query,
      options: widget.searchOptions,
      limits: widget.limits,
    );
    if (!mounted || generation != searchGeneration) return;
    setState(() {
      deepHits = results;
      deepSearching = false;
    });
  }

  Future<void> _openHit(_SearchHit hit) async {
    if (hit.attachment != null) {
      await showDialog<void>(
        context: context,
        builder: (_) => AttachmentPreviewDialog(
          controller: widget.controller,
          itemId: hit.item.id,
          attachment: hit.attachment!,
          text: widget.text,
          limits: widget.limits,
        ),
      );
      return;
    }
    final updated = await showPasswordEditor(
      context,
      text: widget.text,
      item: hit.item,
    );
    if (updated != null) {
      await widget.controller.update(updated);
      await _runDeepSearch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.controller.items;
    final items = all.where((item) {
      final term = query.toLowerCase();
      return term.isEmpty ||
          [
            item.title,
            item.username,
            item.website,
          ].any((field) => field.toLowerCase().contains(term));
    }).toList();
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
        children: [
          Text(
            widget.text.greeting,
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            widget.text.dashboardSubtitle,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          _VaultHeroCard(text: widget.text),
          const SizedBox(height: 18),
          TextField(
            controller: queryController,
            onChanged: (value) {
              setState(() => query = value);
              _runDeepSearch();
            },
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (query.isNotEmpty)
                    IconButton(
                      tooltip: widget.text.clearSearch,
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        queryController.clear();
                        setState(() => query = '');
                        _runDeepSearch();
                      },
                    ),
                  IconButton(
                    tooltip: widget.text.advancedSearch,
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => AdvancedSearchPage(
                          controller: widget.controller,
                          text: widget.text,
                          limits: widget.limits,
                          initialOptions: widget.searchOptions,
                          onOptionsChanged: widget.onSearchOptionsChanged,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              hintText: widget.text.search,
              filled: true,
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: _CountCard(
                  icon: Icons.key_rounded,
                  title: widget.text.passwords,
                  count: widget.text.passwordCount(all.length),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _CountCard(
                  icon: Icons.description_rounded,
                  title: widget.text.documents,
                  count: widget.text.documentCount(
                    all.fold<int>(
                      0,
                      (sum, item) => sum + item.attachments.length,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 26),
          if (query.trim().isNotEmpty) ...[
            Text(
              widget.text.search,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            if (deepSearching)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (deepHits.isEmpty)
              _EmptyState(
                icon: Icons.search_off_rounded,
                title: widget.text.searchNoResults,
                message: widget.text.searchContentHint,
              )
            else
              for (final hit in deepHits)
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    leading: _SettingsIconBadge(
                      icon: hit.attachment == null
                          ? Icons.key_rounded
                          : _attachmentVisual(
                              hit.attachment!.name,
                              context,
                            ).icon,
                      color: hit.attachment == null
                          ? Theme.of(context).colorScheme.primary
                          : _attachmentVisual(
                              hit.attachment!.name,
                              context,
                            ).color,
                    ),
                    title: Text(
                      hit.attachment?.name ?? hit.item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${hit.attachment == null ? hit.item.username : hit.item.title} · ${widget.text.searchMatchSource(hit.matchSource)}\\n${hit.snippet}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    isThreeLine: true,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _openHit(hit),
                  ),
                ),
          ] else ...[
            Text(
              widget.text.recentItems,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            if (items.isEmpty)
              _EmptyState(
                icon: Icons.key_off_rounded,
                title: widget.text.noItems,
                message: widget.text.noItemsHint,
                onAdd: widget.onAdd,
                addLabel: widget.text.addPassword,
              ),
            for (final item in items)
              _ItemTile(
                controller: widget.controller,
                item: item,
                text: widget.text,
                limits: widget.limits,
              ),
          ],
        ],
      ),
    );
  }
}

class _VaultHeroCard extends StatelessWidget {
  const _VaultHeroCard({required this.text});

  final AppText text;

  @override
  Widget build(BuildContext context) {
    final palette = VaultPalette.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: palette.heroGradient,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: palette.heroShadow,
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned(
              right: -28,
              top: -32,
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: .07),
                ),
              ),
            ),
            Positioned(
              right: 36,
              bottom: -48,
              child: Container(
                width: 110,
                height: 110,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: .05),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .26),
                      ),
                    ),
                    child: const Icon(
                      Icons.shield_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          text.appName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          text.dashboardSubtitle,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: .88),
                            fontSize: 13.5,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .16),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.verified_user_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                text.encryptionBadge,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountCard extends StatelessWidget {
  const _CountCard({
    required this.icon,
    required this.title,
    required this.count,
  });
  final IconData icon;
  final String title;
  final String count;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    final isPassword = icon == Icons.key_rounded;
    final accent = isPassword ? scheme.primary : palette.securityAccent;
    final accentBg = isPassword
        ? scheme.primaryContainer
        : palette.securityContainer;
    final accentFg = isPassword
        ? scheme.onPrimaryContainer
        : palette.onSecurityContainer;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accentBg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: accentFg),
                ),
                const Spacer(),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              count,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    required this.controller,
    required this.item,
    required this.text,
    required this.limits,
  });
  final VaultController controller;
  final VaultItem item;
  final AppText text;
  final TransferLimits limits;
  Future<void> edit(BuildContext context) async {
    final updated = await showPasswordEditor(context, text: text, item: item);
    if (updated != null) await controller.update(updated);
  }

  Future<void> remove(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(text.deleteConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(text.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(text.delete),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.remove(item.id);
  }

  Future<void> attach(BuildContext context) async {
    final addedIds = <String>[];
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty) return;
      for (var index = 0; index < files.length; index++) {
        final file = files[index];
        final size = await file.length();
        if (size == null || size > limits.importBytes) {
          throw const FormatException();
        }
        if (!context.mounted) return;
        final outcome = await runTransferWithProgress(
          context,
          text,
          (cancellation, onProgress) async {
            final added = await controller.addAttachmentStream(
              itemId: item.id,
              name: file.name,
              data: file.readAsByteStream(),
              size: size,
              mimeType: file.extension == null
                  ? null
                  : 'application/${file.extension}',
              cancellation: cancellation,
              onProgress: onProgress,
            );
            addedIds.add(added.id);
          },
          label: text.attachmentProgress(file.name, index + 1, files.length),
          progressOffset: index,
          progressTotal: files.length,
        );
        if (outcome != ProgressOutcome.completed) {
          if (context.mounted) {
            showOperationMessage(
              context,
              outcome == ProgressOutcome.canceled
                  ? text.attachmentImportCanceled
                  : text.attachmentFailed,
            );
          }
          if (addedIds.isNotEmpty) {
            await controller.removeAttachments(item.id, addedIds);
            addedIds.clear();
          }
          return;
        }
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(text.attachmentAdded)));
      }
    } catch (_) {
      if (addedIds.isNotEmpty) {
        try {
          await controller.removeAttachments(item.id, addedIds);
        } catch (_) {}
      }
      if (context.mounted) {}
    }
  }

  Future<void> viewAttachments(BuildContext context) async {
    if (item.attachments.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AttachmentListDialog(
        controller: controller,
        item: item,
        text: text,
        limits: limits,
        parentContext: context,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: item.favorite
                ? palette.favoriteContainer
                : scheme.primaryContainer,
            borderRadius: BorderRadius.circular(14),
            border: item.favorite
                ? Border.all(
                    color: palette.favoriteAccent.withValues(alpha: 0.45),
                  )
                : null,
          ),
          child: Icon(
            item.favorite ? Icons.star_rounded : Icons.key_rounded,
            color: item.favorite
                ? palette.favoriteAccent
                : scheme.onPrimaryContainer,
          ),
        ),
        title: Text(
          item.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        subtitle: Text(
          item.username.isEmpty ? text.password : item.username,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.attachments.isNotEmpty)
              IconButton(
                tooltip: text.preview,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: Icon(
                  Icons.folder_open_rounded,
                  color: palette.securityAccent,
                ),
                onPressed: () => viewAttachments(context),
              ),
            IconButton(
              tooltip: text.attach,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: const Icon(Icons.attach_file_rounded),
              onPressed: () => attach(context),
            ),
            IconButton(
              tooltip: text.delete,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: Icon(
                Icons.delete_outline_rounded,
                color: scheme.error.withValues(alpha: 0.85),
              ),
              onPressed: () => remove(context),
            ),
            Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
          ],
        ),
        onTap: () => edit(context),
      ),
    );
  }
}

class AttachmentListDialog extends StatefulWidget {
  const AttachmentListDialog({
    super.key,
    required this.controller,
    required this.item,
    required this.text,
    required this.limits,
    required this.parentContext,
  });

  final VaultController controller;
  final VaultItem item;
  final AppText text;
  final TransferLimits limits;
  final BuildContext parentContext;

  @override
  State<AttachmentListDialog> createState() => _AttachmentListDialogState();
}

class _AttachmentListDialogState extends State<AttachmentListDialog> {
  final selected = <String>{};
  bool deleting = false;
  bool exporting = false;

  Future<bool> _confirmDelete(BuildContext context, String message) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(widget.text.deleteAttachment),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(widget.text.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(widget.text.delete),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _exportSelected() async {
    final entries = [
      for (final attachment in widget.item.attachments)
        if (selected.contains(attachment.id))
          (item: widget.item, attachment: attachment),
    ];
    if (entries.isEmpty || exporting || deleting) return;
    setState(() => exporting = true);
    try {
      await _exportSelectedAttachmentsAsZip(
        context: context,
        controller: widget.controller,
        text: widget.text,
        limits: widget.limits,
        entries: entries,
      );
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  Future<void> _deleteSelected() async {
    final ids = selected.toList();
    if (ids.isEmpty || deleting) return;
    final confirmed = await _confirmDelete(
      context,
      widget.text.selectedAttachments(ids.length),
    );
    if (!confirmed) return;
    setState(() => deleting = true);
    try {
      await widget.controller.removeAttachments(widget.item.id, ids);
      if (mounted) setState(selected.clear);
      if (widget.parentContext.mounted) {
        showOperationMessage(
          widget.parentContext,
          widget.text.attachmentsDeleted(ids.length),
        );
      }
    } catch (_) {
      if (widget.parentContext.mounted) {
        showOperationMessage(
          widget.parentContext,
          widget.text.attachmentDeleteFailed,
        );
      }
    } finally {
      if (mounted) setState(() => deleting = false);
    }
  }

  Future<void> _deleteOne(VaultAttachment attachment) async {
    if (deleting) return;
    final confirmed = await _confirmDelete(
      context,
      widget.text.deleteAttachmentConfirm(attachment.name),
    );
    if (!confirmed) return;
    setState(() => deleting = true);
    try {
      await widget.controller.removeAttachment(widget.item.id, attachment.id);
      if (mounted) setState(() => selected.remove(attachment.id));
      if (widget.parentContext.mounted) {
        showOperationMessage(
          widget.parentContext,
          widget.text.attachmentDeleted,
        );
      }
    } catch (_) {
      if (widget.parentContext.mounted) {
        showOperationMessage(
          widget.parentContext,
          widget.text.attachmentDeleteFailed,
        );
      }
    } finally {
      if (mounted) setState(() => deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final attachments = widget.item.attachments;
        selected.removeWhere(
          (id) => !attachments.any((attachment) => attachment.id == id),
        );
        return AlertDialog(
          title: Text(widget.text.documents),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final attachment in attachments)
                  Builder(
                    builder: (context) {
                      final visual = _attachmentVisual(
                        attachment.name,
                        context,
                      );
                      return ListTile(
                        leading: Checkbox(
                          value: selected.contains(attachment.id),
                          onChanged: deleting
                              ? null
                              : (value) => setState(() {
                                  if (value == true) {
                                    selected.add(attachment.id);
                                  } else {
                                    selected.remove(attachment.id);
                                  }
                                }),
                        ),
                        title: Row(
                          children: [
                            _SettingsIconBadge(
                              icon: visual.icon,
                              color: visual.color,
                              size: 34,
                              iconSize: 18,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                attachment.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(formatFileSize(attachment.size)),
                        trailing: IconButton(
                          tooltip: widget.text.deleteAttachment,
                          onPressed: deleting
                              ? null
                              : () => _deleteOne(attachment),
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                        onTap: () async {
                          Navigator.pop(context);
                          await Future<void>.delayed(
                            const Duration(milliseconds: 180),
                          );
                          if (!widget.parentContext.mounted) return;
                          await showDialog<void>(
                            context: widget.parentContext,
                            builder: (_) => AttachmentPreviewDialog(
                              controller: widget.controller,
                              itemId: widget.item.id,
                              attachment: attachment,
                              text: widget.text,
                              limits: widget.limits,
                            ),
                          );
                        },
                      );
                    },
                  ),
              ],
            ),
          ),
          actions: [
            if (selected.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.text.selectedAttachments(selected.length),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: deleting || exporting
                                ? null
                                : _exportSelected,
                            icon: exporting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.archive_outlined, size: 18),
                            label: Text(
                              widget.text.export,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: deleting || exporting
                                ? null
                                : _deleteSelected,
                            icon: const Icon(
                              Icons.delete_sweep_outlined,
                              size: 18,
                            ),
                            label: Text(
                              widget.text.delete,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            TextButton(
              onPressed: deleting || exporting
                  ? null
                  : () => Navigator.pop(context),
              child: Text(widget.text.cancel),
            ),
          ],
        );
      },
    );
  }
}

class _PdfPreviewPane extends StatefulWidget {
  const _PdfPreviewPane({
    required this.data,
    required this.sourceName,
    required this.controller,
    required this.onReady,
    required this.onPageChanged,
  });

  final Uint8List data;
  final String sourceName;
  final PdfViewerController controller;
  final VoidCallback onReady;
  final ValueChanged<int?> onPageChanged;

  @override
  State<_PdfPreviewPane> createState() => _PdfPreviewPaneState();
}

class _PdfPreviewPaneState extends State<_PdfPreviewPane> {
  late final PdfDocumentRefData documentRef;

  @override
  void initState() {
    super.initState();
    documentRef = PdfDocumentRefData(
      widget.data,
      sourceName: widget.sourceName,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PdfViewer(
      documentRef,
      controller: widget.controller,
      params: PdfViewerParams(
        onViewerReady: (_, _) => widget.onReady(),
        onPageChanged: widget.onPageChanged,
      ),
    );
  }
}

class _ArchivePasswordDialog extends StatefulWidget {
  const _ArchivePasswordDialog({required this.text});

  final AppText text;

  @override
  State<_ArchivePasswordDialog> createState() => _ArchivePasswordDialogState();
}

class _ArchivePasswordDialogState extends State<_ArchivePasswordDialog> {
  final password = TextEditingController();

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.archivePassword),
      content: TextField(
        controller: password,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (password.text.isNotEmpty) Navigator.pop(context, password.text);
        },
        decoration: InputDecoration(
          hintText: widget.text.archivePasswordHint,
          prefixIcon: const Icon(Icons.lock_outline_rounded),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: password.text.isEmpty
              ? null
              : () => Navigator.pop(context, password.text),
          child: Text(widget.text.unlock),
        ),
      ],
    );
  }
}

class _ArchiveTreeNode {
  _ArchiveTreeNode({required this.name});

  final String name;
  bool directory = false;
  int size = 0;
  final Map<String, _ArchiveTreeNode> children = {};

  int get fileCount => directory
      ? children.values.fold(0, (sum, child) => sum + child.fileCount)
      : 1;

  int get folderCount => directory
      ? children.values.fold(
          0,
          (sum, child) => sum + (child.directory ? 1 + child.folderCount : 0),
        )
      : 0;
}

class AttachmentPreviewDialog extends StatefulWidget {
  const AttachmentPreviewDialog({
    super.key,
    required this.controller,
    required this.itemId,
    required this.attachment,
    required this.text,
    required this.limits,
  });

  final VaultController controller;
  final String itemId;
  final VaultAttachment attachment;
  final AppText text;
  final TransferLimits limits;

  @override
  State<AttachmentPreviewDialog> createState() =>
      _AttachmentPreviewDialogState();
}

class _AttachmentPreviewDialogState extends State<AttachmentPreviewDialog> {
  final content = TextEditingController();
  final pdfController = PdfViewerController();
  final imageTransform = TransformationController();
  final expandedArchiveFolders = <String>{};
  List<int>? bytes;
  List<ArchiveEntryView>? archiveEntries;
  String? error;
  String? legacyText;
  office.XlsWorkbook? legacyWorkbook;
  int legacySheetIndex = 0;
  bool _archivePasswordPrompted = false;
  String? archivePassword;
  bool loading = true;
  bool saving = false;
  bool exporting = false;
  bool csvEditing = false;
  bool pdfReady = false;
  double imageScale = 1;
  int pdfPage = 1;
  AttachmentProgress progress = const AttachmentProgress(
    completed: 0,
    total: 0,
  );

  bool _officeExtension() {
    final name = widget.attachment.name.toLowerCase();
    return name.endsWith('.docx') ||
        name.endsWith('.xlsx') ||
        name.endsWith('.pptx');
  }

  bool get isCsv => widget.attachment.name.toLowerCase().endsWith('.csv');

  bool get isText {
    final name = widget.attachment.name.toLowerCase();
    return [
      '.txt',
      '.md',
      '.csv',
      '.json',
      '.xml',
      '.html',
      '.css',
      '.log',
      '.ini',
      '.yaml',
      '.yml',
      '.toml',
    ].any(name.endsWith);
  }

  bool get isImage {
    final name = widget.attachment.name.toLowerCase();
    return [
      '.png',
      '.jpg',
      '.jpeg',
      '.webp',
      '.gif',
      '.bmp',
    ].any(name.endsWith);
  }

  bool get isArchive {
    final name = widget.attachment.name.toLowerCase();
    return ['.zip', '.tar', '.tgz', '.gz', '.bz2'].any(name.endsWith);
  }

  bool get isPdf => widget.attachment.name.toLowerCase().endsWith('.pdf');

  bool get isLegacyPpt => widget.attachment.name.toLowerCase().endsWith('.ppt');

  bool get isLegacyOffice {
    final name = widget.attachment.name.toLowerCase();
    return name.endsWith('.doc') ||
        name.endsWith('.xls') ||
        name.endsWith('.ppt');
  }

  bool get isOfficeDocument => _officeExtension() || isLegacyOffice;

  bool get isEditableText => isText && (!isCsv || csvEditing);

  OfficeDocument? officeDocument;

  bool get isOffice => _officeExtension();
  bool get hasLegacyDocument => legacyText != null || legacyWorkbook != null;

  int get previewLimit => isOfficeDocument
      ? widget.limits.officePreviewBytes
      : isText
      ? widget.limits.textPreviewBytes
      : isImage
      ? widget.limits.imagePreviewBytes
      : isArchive
      ? widget.limits.archivePreviewBytes
      : widget.limits.pdfPreviewBytes;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    content.dispose();
    imageTransform.dispose();
    super.dispose();
  }

  void setImageScale(double value) {
    final next = value.clamp(.5, 6.0).toDouble();
    final viewport = MediaQuery.sizeOf(context);
    setState(() {
      imageScale = next;
      imageTransform.value = next == 1
          ? Matrix4.identity()
          : (Matrix4.identity()
              ..translateByDouble(viewport.width / 2, viewport.height / 2, 0, 1)
              ..scaleByDouble(next, next, next, 1)
              ..translateByDouble(
                -viewport.width / 2,
                -viewport.height / 2,
                0,
                1,
              ));
    });
  }

  void toggleImageZoom() {
    setImageScale(imageScale > 1.1 ? 1 : 2);
  }

  Future<void> _requestArchivePassword() async {
    if (!mounted || _archivePasswordPrompted || bytes == null) return;
    _archivePasswordPrompted = true;
    while (mounted) {
      final password = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ArchivePasswordDialog(text: widget.text),
      );
      if (password == null) {
        if (mounted) {
          setState(() => error = widget.text.archivePasswordCanceled);
        }
        return;
      }
      try {
        final entries = const ArchiveInspector().list(
          bytes!,
          fileName: widget.attachment.name,
          password: password,
        );
        if (mounted) {
          setState(() {
            archivePassword = password;
            archiveEntries = entries;
            error = null;
          });
        }
        return;
      } on archive_plus.ArchivePasswordException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(widget.text.archivePasswordWrong)),
          );
        }
      } on aes_archive.ArchivePasswordException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(widget.text.archivePasswordWrong)),
          );
        }
      } on aes_archive.ArchiveMacException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(widget.text.archivePasswordWrong)),
          );
        }
      } catch (_) {
        if (mounted) setState(() => error = widget.text.archivePasswordWrong);
        return;
      }
    }
  }

  String _previewFailure(Object exception) {
    if (isLegacyPpt) return widget.text.legacyPptUnsupported;
    if (isLegacyOffice) return widget.text.legacyOfficePreviewFailed;
    if (isOfficeDocument) return widget.text.officePreviewFailed;
    if (isPdf) return widget.text.pdfPreviewFailed;
    return widget.text.noPreview;
  }

  void _validateOfficePackage(List<int> loaded) {
    final data = Uint8List.fromList(loaded);
    final lower = widget.attachment.name.toLowerCase();
    if (lower.endsWith('.docx')) {
      office.read(data);
    } else if (lower.endsWith('.xlsx')) {
      office.readXlsx(data);
    } else if (lower.endsWith('.pptx')) {
      office.readPptx(data);
    } else if (lower.endsWith('.doc')) {
      office.extractDocText(data, maxCharacters: 1);
    } else if (lower.endsWith('.xls')) {
      office.readXls(data, maxRows: 1, maxColumns: 32);
    } else if (lower.endsWith('.ppt')) {
      office.extractPptText(data, maxCharacters: 1);
    }
  }

  void _validatePdf(List<int> loaded) {
    if (loaded.length < 5 || String.fromCharCodes(loaded.take(5)) != '%PDF-') {
      throw const FormatException('Invalid PDF header');
    }
  }

  Future<void> load() async {
    try {
      if (!isText && !isImage && !isArchive && !isPdf && !isOfficeDocument) {
        error = widget.text.previewUnsupportedType;
        return;
      }
      if (widget.attachment.size > previewLimit) {
        error = widget.text.previewLimitExceeded;
        return;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in widget.controller.readAttachmentStream(
        widget.attachment.id,
        onProgress: (value) {
          if (mounted) setState(() => progress = value);
        },
      )) {
        builder.add(chunk);
      }
      final loaded = builder.takeBytes();
      bytes = loaded;
      if (isLegacyPpt) {
        error = widget.text.legacyPptUnsupported;
        return;
      }
      final lowerName = widget.attachment.name.toLowerCase();
      if (lowerName.endsWith('.doc')) {
        legacyText = office.extractDocText(
          Uint8List.fromList(loaded),
          maxCharacters: 1000000,
        );
        return;
      }
      if (lowerName.endsWith('.xls')) {
        legacyWorkbook = office.readXls(
          Uint8List.fromList(loaded),
          maxRows: 2000,
          maxColumns: 200,
        );
        return;
      }
      if (isOfficeDocument) {
        _validateOfficePackage(loaded);
      }
      if (isPdf) {
        _validatePdf(loaded);
      }
      if (isArchive) {
        try {
          archiveEntries = const ArchiveInspector().list(
            loaded,
            fileName: widget.attachment.name,
          );
        } on archive_plus.ArchivePasswordException {
          if (mounted) {
            setState(() {
              loading = false;
              bytes = loaded;
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _requestArchivePassword();
            });
          }
          return;
        } on aes_archive.ArchivePasswordException {
          if (mounted) {
            setState(() {
              loading = false;
              bytes = loaded;
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _requestArchivePassword();
            });
          }
          return;
        }
      }
      if (isText) {
        content.text = utf8.decode(loaded, allowMalformed: true);
      }
    } catch (exception) {
      error = _previewFailure(exception);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> export() async {
    if (exporting) return;
    setState(() => exporting = true);
    try {
      Uri? destination;
      if (FilePicker.supportsSaveFileFromStream) {
        final outcome = await runTransferWithProgress(context, widget.text, (
          cancellation,
          onProgress,
        ) async {
          destination = await FilePicker.saveFileFromStream(
            fileName: widget.attachment.name,
            data: widget.controller
                .readAttachmentStream(
                  widget.attachment.id,
                  cancellation: cancellation,
                  onProgress: onProgress,
                )
                .map(Uint8List.fromList),
            mimeType: widget.attachment.mimeType ?? 'application/octet-stream',
          );
        });
        if (!mounted) return;
        final message = switch (outcome) {
          ProgressOutcome.completed =>
            destination == null
                ? widget.text.exportCanceled
                : widget.text.attachmentExported,
          ProgressOutcome.canceled => widget.text.exportCanceled,
          ProgressOutcome.failed => widget.text.attachmentExportFailed,
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final data =
          bytes ?? await widget.controller.readAttachment(widget.attachment.id);
      if (data.length > widget.limits.exportBytes) {
        throw const FormatException();
      }
      destination = await FilePicker.saveFile(
        fileName: widget.attachment.name,
        bytes: Uint8List.fromList(data),
        mimeType: widget.attachment.mimeType ?? 'application/octet-stream',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? widget.text.exportCanceled
                : widget.text.attachmentExported,
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        showOperationMessage(context, widget.text.attachmentExportFailed);
      }
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  Future<void> saveText() async {
    setState(() => saving = true);
    try {
      final original = bytes;
      if (original == null) return;
      final updated = utf8.encode(content.text);
      await widget.controller.replaceAttachment(
        itemId: widget.itemId,
        attachmentId: widget.attachment.id,
        data: updated,
      );
      if (mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _officeFrame(BuildContext context, Widget child) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: .7),
          ),
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withValues(alpha: .12),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(18), child: child),
      ),
    );
  }

  Widget _packageOfficeBody(BuildContext context) {
    final file = office.OfficeFile(
      fileName: widget.attachment.name,
      bytes: Uint8List.fromList(bytes!),
    );
    final extension = widget.attachment.name.toLowerCase();
    final isLegacy =
        extension.endsWith('.doc') ||
        extension.endsWith('.xls') ||
        extension.endsWith('.ppt');
    if (isLegacy) {
      return _officeFrame(
        context,
        flutter_material.MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: flutter_material.Theme.of(context),
          locale: Locale(
            widget.text.language == AppLanguage.vietnamese ? 'vi' : 'en',
          ),
          supportedLocales: const [Locale('en'), Locale('vi')],
          localizationsDelegates: [
            // ignore: deprecated_member_use
            ...flutter_localizations.GlobalMaterialLocalizations.delegates,
          ],
          home: office.LegacyPreview(file: file, showTitleBar: false),
        ),
      );
    }
    return _officeFrame(
      context,
      office.OfficePreview(file: file, showTitleBar: false),
    );
  }

  Widget _legacyBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final workbook = legacyWorkbook;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            widget.text.legacyOfficeBasicWarning,
            style: TextStyle(color: scheme.onSecondaryContainer, fontSize: 12),
          ),
        ),
        Expanded(
          child: workbook == null
              ? SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: Text(legacyText ?? ''),
                )
              : Column(
                  children: [
                    if (workbook.sheets.length > 1)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            for (
                              var index = 0;
                              index < workbook.sheets.length;
                              index++
                            )
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ChoiceChip(
                                  label: Text(workbook.sheets[index].name),
                                  selected: index == legacySheetIndex,
                                  onSelected: (_) =>
                                      setState(() => legacySheetIndex = index),
                                ),
                              ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: _legacySheetTable(
                        context,
                        workbook.sheets[legacySheetIndex],
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _legacySheetTable(BuildContext context, office.XlsSheet sheet) {
    final scheme = Theme.of(context).colorScheme;
    final columns = sheet.columnCount;
    final rows = sheet.rowCount;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const FixedColumnWidth(120),
          border: TableBorder.all(color: scheme.outlineVariant),
          children: [
            for (var row = 0; row < rows; row++)
              TableRow(
                decoration: row == 0
                    ? BoxDecoration(color: scheme.primaryContainer)
                    : null,
                children: [
                  for (var column = 0; column < columns; column++)
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        sheet.cellAt(row, column)?.text ?? '',
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontWeight: row == 0
                              ? FontWeight.w700
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  _ArchiveTreeNode _archiveTree() {
    final root = _ArchiveTreeNode(name: '');
    for (final entry in archiveEntries ?? const <ArchiveEntryView>[]) {
      final parts = entry.name
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList();
      var current = root;
      for (var index = 0; index < parts.length; index++) {
        final part = parts[index];
        final child = current.children.putIfAbsent(
          part,
          () => _ArchiveTreeNode(name: part),
        );
        final last = index == parts.length - 1;
        child.directory = child.directory || !last || entry.directory;
        if (last && !entry.directory) child.size = entry.size;
        current = child;
      }
    }
    return root;
  }

  List<_ArchiveTreeNode> _sortedArchiveChildren(_ArchiveTreeNode node) {
    final children = node.children.values.toList();
    children.sort((left, right) {
      if (left.directory != right.directory) return left.directory ? -1 : 1;
      return left.name.toLowerCase().compareTo(right.name.toLowerCase());
    });
    return children;
  }

  Widget _archiveTreeNode(BuildContext context, _ArchiveTreeNode node) {
    final key = node.name;
    if (!node.directory) {
      return ListTile(
        dense: true,
        contentPadding: const EdgeInsets.only(left: 12, right: 8),
        leading: const Icon(Icons.insert_drive_file_outlined),
        title: Text(node.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Text(formatFileSize(node.size)),
      );
    }
    final children = _sortedArchiveChildren(node);
    return ExpansionTile(
      key: ValueKey('archive-folder-$key'),
      initiallyExpanded: expandedArchiveFolders.contains(key),
      onExpansionChanged: (expanded) => setState(() {
        if (expanded) {
          expandedArchiveFolders.add(key);
        } else {
          expandedArchiveFolders.remove(key);
        }
      }),
      tilePadding: const EdgeInsets.symmetric(horizontal: 8),
      childrenPadding: const EdgeInsets.only(left: 16),
      leading: const Icon(Icons.folder_outlined),
      title: Text(node.name),
      subtitle: Text(
        widget.text.archiveNodeSummary(node.fileCount, node.folderCount),
      ),
      children: [
        for (final child in children) _archiveTreeNode(context, child),
      ],
    );
  }

  Widget _archiveBody(BuildContext context) {
    final entries = archiveEntries ?? const <ArchiveEntryView>[];
    final root = _archiveTree();
    final folders = entries.where((entry) => entry.directory).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.secondaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(
                Icons.verified_user_outlined,
                color: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.text.archiveSummary(entries.length, folders),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              for (final child in _sortedArchiveChildren(root))
                _archiveTreeNode(context, child),
            ],
          ),
        ),
      ],
    );
  }

  Widget _csvBody(BuildContext context) {
    final document = CsvDocument.parse(content.text);
    if (document.rows.isEmpty || document.columnCount == 0) {
      return Center(child: Text(widget.text.csvEmpty));
    }

    final columns = document.columnCount;
    final widths = List<double>.generate(columns, (column) {
      var longest = 12;
      for (final row in document.rows.take(40)) {
        final value = column < row.length ? row[column] : '';
        longest = max(longest, value.length.clamp(0, 28));
      }
      return (longest * 7.2 + 32).clamp(116, 260).toDouble();
    });
    final tableWidth = widths.fold<double>(0, (sum, width) => sum + width);
    final delimiter = document.delimiter == '\t' ? 'TAB' : document.delimiter;

    Widget cell(String value, {required bool header}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        alignment: Alignment.centerLeft,
        child: Text(
          value,
          maxLines: header ? 2 : 3,
          overflow: TextOverflow.ellipsis,
          style: header ? const TextStyle(fontWeight: FontWeight.w800) : null,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.table_chart_outlined,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.text.csvSummary(
                            document.rows.length,
                            columns,
                            delimiter,
                            document.truncated,
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: max(constraints.maxWidth - 24, tableWidth),
                  ),
                  child: Table(
                    border: TableBorder.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    columnWidths: {
                      for (var index = 0; index < widths.length; index++)
                        index: FixedColumnWidth(widths[index]),
                    },
                    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                    children: [
                      for (
                        var rowIndex = 0;
                        rowIndex < document.rows.length;
                        rowIndex++
                      )
                        TableRow(
                          decoration: BoxDecoration(
                            color: rowIndex == 0
                                ? Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer
                                : rowIndex.isEven
                                ? Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: .32)
                                : null,
                          ),
                          children: [
                            for (var column = 0; column < columns; column++)
                              cell(
                                column < document.rows[rowIndex].length
                                    ? document.rows[rowIndex][column]
                                    : '',
                                header: rowIndex == 0,
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _previewBody(BuildContext context) {
    if (loading) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.lock_open_rounded, size: 48),
                const SizedBox(height: 18),
                Semantics(
                  label: widget.text.processing,
                  child: LinearProgressIndicator(
                    value: progress.total > 0 ? progress.fraction : null,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  progress.total > 0
                      ? '${(progress.fraction * 100).toStringAsFixed(0)}%'
                      : widget.text.processing,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 48),
              const SizedBox(height: 12),
              Text(error!, textAlign: TextAlign.center),
            ],
          ),
        ),
      );
    }
    if (isCsv && !csvEditing) return _csvBody(context);
    if (isEditableText) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: content,
          expands: true,
          maxLines: null,
          minLines: null,
          textAlignVertical: TextAlignVertical.top,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
      );
    }
    if (hasLegacyDocument) return _legacyBody(context);
    if (isOffice) return _packageOfficeBody(context);
    if (isImage) {
      return GestureDetector(
        onDoubleTap: toggleImageZoom,
        child: InteractiveViewer(
          transformationController: imageTransform,
          minScale: .5,
          maxScale: 6,
          boundaryMargin: const EdgeInsets.all(48),
          panEnabled: true,
          scaleEnabled: true,
          onInteractionUpdate: (_) {
            final scale = imageTransform.value.getMaxScaleOnAxis();
            if ((scale - imageScale).abs() > .01 && mounted) {
              setState(() => imageScale = scale.clamp(.5, 6.0).toDouble());
            }
          },
          child: Center(
            child: Image.memory(
              Uint8List.fromList(bytes!),
              fit: BoxFit.contain,
              cacheWidth: sqrt(widget.limits.imageDecodePixels).round(),
              cacheHeight: sqrt(widget.limits.imageDecodePixels).round(),
              errorBuilder: (context, error, stackTrace) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    widget.text.imagePreviewFailed,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (isArchive) return _archiveBody(context);
    if (isPdf) {
      return Stack(
        children: [
          _PdfPreviewPane(
            data: Uint8List.fromList(bytes!),
            sourceName: widget.attachment.name,
            controller: pdfController,
            onReady: () {
              if (mounted) setState(() => pdfReady = true);
            },
            onPageChanged: (page) {
              if (mounted && page != null) setState(() => pdfPage = page);
            },
          ),
          if (!pdfReady)
            const Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(),
            ),
        ],
      );
    }
    return Center(
      child: Text(widget.text.noPreview, textAlign: TextAlign.center),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  widget.attachment.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                formatFileSize(widget.attachment.size),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          actions: [
            Semantics(
              button: true,
              label: widget.text.export,
              child: IconButton(
                tooltip: widget.text.export,
                onPressed: loading || exporting ? null : export,
                icon: const Icon(Icons.ios_share_rounded),
              ),
            ),
            if (isCsv && !loading && error == null && !csvEditing)
              Semantics(
                button: true,
                label: widget.text.editCsv,
                child: IconButton(
                  tooltip: widget.text.editCsv,
                  onPressed: () => setState(() => csvEditing = true),
                  icon: const Icon(Icons.edit_outlined),
                ),
              ),
            Semantics(
              button: true,
              label: widget.text.cancel,
              child: IconButton(
                tooltip: widget.text.cancel,
                onPressed: exporting ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
        body: SafeArea(child: _previewBody(context)),
        bottomNavigationBar: isImage && !loading && error == null
            ? SafeArea(
                minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Zoom out',
                      onPressed: imageScale > .5
                          ? () => setImageScale(imageScale - .5)
                          : null,
                      icon: const Icon(Icons.zoom_out_rounded),
                    ),
                    Text(
                      '${(imageScale * 100).round()}%',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    IconButton(
                      tooltip: 'Reset zoom',
                      onPressed: imageScale == 1
                          ? null
                          : () => setImageScale(1),
                      icon: const Icon(Icons.center_focus_strong_rounded),
                    ),
                    IconButton(
                      tooltip: 'Zoom in',
                      onPressed: imageScale < 6
                          ? () => setImageScale(imageScale + .5)
                          : null,
                      icon: const Icon(Icons.zoom_in_rounded),
                    ),
                  ],
                ),
              )
            : isPdf && !loading && error == null
            ? SafeArea(
                minimum: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                child: Builder(
                  builder: (context) {
                    final ready = pdfReady;
                    final page = pdfPage;
                    final pageCount = ready ? pdfController.pageCount : 0;
                    return Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'Zoom out',
                          onPressed: ready ? pdfController.zoomDown : null,
                          icon: const Icon(Icons.zoom_out_rounded),
                        ),
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: ready && page > 1
                              ? () =>
                                    pdfController.goToPage(pageNumber: page - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded),
                        ),
                        Text(
                          ready ? '$page / $pageCount' : widget.text.processing,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: ready && page < pageCount
                              ? () =>
                                    pdfController.goToPage(pageNumber: page + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right_rounded),
                        ),
                        IconButton(
                          tooltip: 'Zoom in',
                          onPressed: ready ? pdfController.zoomUp : null,
                          icon: const Icon(Icons.zoom_in_rounded),
                        ),
                      ],
                    );
                  },
                ),
              )
            : (isEditableText && !loading && error == null)
            ? SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  onPressed: saving ? null : saveText,
                  icon: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
                  label: Text(widget.text.save),
                ),
              )
            : null,
      ),
    );
  }
}

class _AdvancedSecurityDialog extends StatefulWidget {
  const _AdvancedSecurityDialog({required this.text, required this.onAccepted});

  final AppText text;
  final VoidCallback onAccepted;

  @override
  State<_AdvancedSecurityDialog> createState() =>
      _AdvancedSecurityDialogState();
}

class _AdvancedSecurityDialogState extends State<_AdvancedSecurityDialog> {
  bool accepted = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.advancedSecurityTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.text.advancedSecurityWarning),
            const SizedBox(height: 16),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: accepted,
              onChanged: (value) => setState(() => accepted = value ?? false),
              title: Text(widget.text.advancedSecurityAccepted),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: accepted ? widget.onAccepted : null,
          child: Text(widget.text.enable),
        ),
      ],
    );
  }
}

Future<VaultItem?> showPasswordEditor(
  BuildContext context, {
  required AppText text,
  VaultItem? item,
}) {
  return Navigator.of(context).push<VaultItem>(
    material_ui.MaterialPageRoute(
      builder: (_) => PasswordDialog(text: text, item: item),
    ),
  );
}

class PasswordDialog extends StatefulWidget {
  const PasswordDialog({super.key, required this.text, this.item});
  final AppText text;
  final VaultItem? item;
  @override
  State<PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<PasswordDialog> {
  late final TextEditingController title, username, password, website, notes;
  bool favorite = false;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    final item = widget.item;
    title = TextEditingController(text: item?.title);
    username = TextEditingController(text: item?.username);
    password = TextEditingController(text: item?.password);
    website = TextEditingController(text: item?.website);
    notes = TextEditingController(text: item?.notes);
    favorite = item?.favorite ?? false;
  }

  @override
  void dispose() {
    title.dispose();
    username.dispose();
    password.dispose();
    website.dispose();
    notes.dispose();
    super.dispose();
  }

  void generatePassword() {
    const alphabet =
        'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%^*-_=+';
    final random = Random.secure();
    password.text = List.generate(
      20,
      (_) => alphabet[random.nextInt(alphabet.length)],
    ).join();
  }

  Future<void> copyPassword() async {
    if (password.text.isEmpty) return;
    await clipboardGuard.copyAndClearIfUnchanged(password.text);
    if (mounted) {
      material_ui.ScaffoldMessenger.of(context).showSnackBar(
        material_ui.SnackBar(content: material_ui.Text(widget.text.copied)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = material_ui.Theme.of(context).colorScheme;
    return material_ui.Scaffold(
      appBar: material_ui.AppBar(
        title: material_ui.Text(
          widget.item == null
              ? widget.text.addPassword
              : widget.text.editPassword,
        ),
      ),
      body: material_ui.ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        children: [
          material_ui.Text(
            widget.item == null
                ? widget.text.addPassword
                : widget.text.editPassword,
            style: material_ui.Theme.of(context).textTheme.headlineSmall
                ?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w800,
                ),
          ),
          const SizedBox(height: 20),
          _field(title, widget.text.title),
          _field(username, widget.text.username),
          _field(password, widget.text.password, secret: true),
          _field(website, widget.text.website),
          _field(notes, widget.text.notes, maxLines: 7),
          material_ui.Card(
            margin: const EdgeInsets.only(top: 4),
            child: material_ui.CheckboxListTile(
              value: favorite,
              onChanged: saving
                  ? null
                  : (value) => setState(() {
                      favorite = value ?? false;
                    }),
              title: material_ui.Text(widget.text.favorites),
              secondary: material_ui.Icon(
                favorite
                    ? material_ui.Icons.star_rounded
                    : material_ui.Icons.star_outline_rounded,
                color: favorite ? scheme.primary : null,
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: material_ui.SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 10, 20, 16),
        child: material_ui.SizedBox(
          height: 68,
          child: material_ui.Center(
            child: material_ui.ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: material_ui.Row(
                children: [
                  material_ui.Expanded(
                    child: material_ui.OutlinedButton(
                      onPressed: saving ? null : () => Navigator.pop(context),
                      child: material_ui.Text(widget.text.cancel),
                    ),
                  ),
                  const SizedBox(width: 12),
                  material_ui.Expanded(
                    flex: 2,
                    child: material_ui.FilledButton.icon(
                      onPressed: saving ? null : save,
                      icon: saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: material_ui.CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : const material_ui.Icon(
                              material_ui.Icons.save_rounded,
                            ),
                      label: material_ui.Text(widget.text.save),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool secret = false,
    int maxLines = 1,
  }) {
    final scheme = material_ui.Theme.of(context).colorScheme;
    final field = material_ui.TextField(
      controller: controller,
      obscureText: secret,
      maxLines: secret ? 1 : maxLines,
      style: material_ui.TextStyle(color: scheme.onSurface),
      decoration: material_ui.InputDecoration(
        labelText: label,
        labelStyle: material_ui.TextStyle(color: scheme.onSurfaceVariant),
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        border: material_ui.OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: material_ui.OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: material_ui.OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
      ),
    );
    return material_ui.Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: secret
          ? material_ui.Row(
              children: [
                material_ui.Expanded(child: field),
                material_ui.IconButton(
                  tooltip: widget.text.generate,
                  icon: const material_ui.Icon(
                    material_ui.Icons.refresh_rounded,
                  ),
                  onPressed: generatePassword,
                ),
                material_ui.IconButton(
                  tooltip: widget.text.copy,
                  icon: const material_ui.Icon(material_ui.Icons.copy_rounded),
                  onPressed: copyPassword,
                ),
              ],
            )
          : field,
    );
  }

  void save() {
    if (title.text.trim().isEmpty) return;
    final now = DateTime.now().toUtc();
    Navigator.pop(
      context,
      VaultItem(
        id: widget.item?.id ?? now.microsecondsSinceEpoch.toString(),
        title: title.text.trim(),
        username: username.text,
        password: password.text,
        website: website.text,
        notes: notes.text,
        favorite: favorite,
        updatedAt: now,
        attachments: widget.item?.attachments,
      ),
    );
  }
}

class PasswordListPage extends StatefulWidget {
  const PasswordListPage({
    super.key,
    required this.controller,
    required this.text,
    required this.limits,
    required this.searchOptions,
    required this.onSearchOptionsChanged,
  });

  final VaultController controller;
  final AppText text;
  final TransferLimits limits;
  final AdvancedSearchOptions searchOptions;
  final ValueChanged<AdvancedSearchOptions> onSearchOptionsChanged;

  @override
  State<PasswordListPage> createState() => _PasswordListPageState();
}

class _PasswordListPageState extends State<PasswordListPage> {
  final queryController = TextEditingController();
  String query = '';

  @override
  void dispose() {
    queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.controller.items.where((item) {
      final term = query.toLowerCase();
      return term.isEmpty ||
          [
            item.title,
            item.username,
            item.website,
          ].any((value) => value.toLowerCase().contains(term));
    }).toList();
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 180),
        children: [
          Text(
            widget.text.passwords,
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: queryController,
            onChanged: (value) => setState(() => query = value),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (query.isNotEmpty)
                    IconButton(
                      tooltip: widget.text.clearSearch,
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        queryController.clear();
                        setState(() => query = '');
                      },
                    ),
                  IconButton(
                    tooltip: widget.text.advancedSearch,
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => AdvancedSearchPage(
                          controller: widget.controller,
                          text: widget.text,
                          limits: widget.limits,
                          initialOptions: widget.searchOptions,
                          onOptionsChanged: widget.onSearchOptionsChanged,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              hintText: widget.text.search,
              filled: true,
            ),
          ),
          const SizedBox(height: 16),
          if (items.isEmpty)
            _EmptyState(
              icon: Icons.key_off_rounded,
              title: widget.text.noItems,
              message: widget.text.noItemsHint,
            ),
          for (final item in items)
            _ItemTile(
              controller: widget.controller,
              item: item,
              text: widget.text,
              limits: widget.limits,
            ),
        ],
      ),
    );
  }
}

class AdvancedSearchOptions {
  const AdvancedSearchOptions({
    this.passwords = true,
    this.attachments = true,
    this.content = true,
    this.notes = true,
    this.favoritesOnly = false,
  });

  final bool passwords;
  final bool attachments;
  final bool content;
  final bool notes;
  final bool favoritesOnly;

  AdvancedSearchOptions copyWith({
    bool? passwords,
    bool? attachments,
    bool? content,
    bool? notes,
    bool? favoritesOnly,
  }) => AdvancedSearchOptions(
    passwords: passwords ?? this.passwords,
    attachments: attachments ?? this.attachments,
    content: content ?? this.content,
    notes: notes ?? this.notes,
    favoritesOnly: favoritesOnly ?? this.favoritesOnly,
  );
}

class _SearchHit {
  const _SearchHit({
    required this.item,
    this.attachment,
    required this.matchSource,
    required this.snippet,
  });

  final VaultItem item;
  final VaultAttachment? attachment;
  final String matchSource;
  final String snippet;
}

bool _matchesAllTerms(String value, List<String> terms) {
  final normalized = value.toLowerCase();
  return terms.every(normalized.contains);
}

String _searchSnippet(String value, List<String> terms) {
  final normalized = value.trim().replaceAll(RegExp(r'\\s+'), ' ');
  if (normalized.isEmpty) return '';
  final lower = normalized.toLowerCase();
  final index = terms
      .map(lower.indexOf)
      .where((index) => index >= 0)
      .fold<int>(0, (best, index) => best == 0 ? index : min(best, index));
  if (normalized.length <= 140) return normalized;
  final start = max(0, index - 45);
  final end = min(normalized.length, start + 140);
  return '${start > 0 ? '…' : ''}${normalized.substring(start, end)}${end < normalized.length ? '…' : ''}';
}

bool _isSearchableTextName(String name) {
  final lower = name.toLowerCase();
  return [
    '.txt',
    '.md',
    '.csv',
    '.json',
    '.xml',
    '.html',
    '.css',
    '.log',
    '.ini',
    '.yaml',
    '.yml',
    '.toml',
  ].any(lower.endsWith);
}

bool _isSearchableOfficeName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.docx') ||
      lower.endsWith('.xlsx') ||
      lower.endsWith('.pptx');
}

Future<String?> _readSearchableAttachmentContent(
  VaultController controller,
  VaultAttachment attachment,
  TransferLimits limits,
) async {
  final name = attachment.name.toLowerCase();
  final isPdf = name.endsWith('.pdf');
  if (!_isSearchableTextName(name) &&
      !_isSearchableOfficeName(name) &&
      !isPdf) {
    return null;
  }
  final limit = isPdf ? limits.pdfPreviewBytes : limits.textPreviewBytes;
  if (attachment.size > limit) return null;
  final bytes = await controller.readAttachment(attachment.id);
  if (_isSearchableOfficeName(name)) {
    return const OfficeDocumentCodec().inspect(bytes, attachment.name).text;
  }
  if (!isPdf) return utf8.decode(bytes, allowMalformed: true);

  final document = await PdfDocument.openData(
    Uint8List.fromList(bytes),
    sourceName: attachment.name,
    useProgressiveLoading: false,
  );
  try {
    final content = StringBuffer();
    for (final page in document.pages.take(30)) {
      final pageText = await page.loadStructuredText();
      content.write(pageText.fullText);
      if (content.length >= 500000) break;
    }
    return content.toString();
  } finally {
    await document.dispose();
  }
}

Future<List<_SearchHit>> _performAdvancedSearch({
  required VaultController controller,
  required String query,
  required AdvancedSearchOptions options,
  required TransferLimits limits,
}) async {
  final terms = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\\s+'))
      .where((term) => term.isNotEmpty)
      .toList();
  if (terms.isEmpty) return const [];
  final hits = <_SearchHit>[];
  for (final item in controller.items) {
    if (options.favoritesOnly && !item.favorite) continue;
    if (options.passwords) {
      final fields = [item.title, item.username, item.website];
      if (options.notes) fields.add(item.notes);
      final value = fields.join('\\n');
      if (_matchesAllTerms(value, terms)) {
        hits.add(
          _SearchHit(
            item: item,
            matchSource: item.favorite ? 'favorite' : 'password',
            snippet: _searchSnippet(value, terms),
          ),
        );
      }
    }
    if (!options.attachments) continue;
    for (final attachment in item.attachments) {
      final sources = <String>[];
      var snippet = '';
      if (_matchesAllTerms(attachment.name, terms)) sources.add('filename');
      if (options.content) {
        try {
          final content = await _readSearchableAttachmentContent(
            controller,
            attachment,
            limits,
          );
          if (content != null && _matchesAllTerms(content, terms)) {
            sources.add('content');
            snippet = _searchSnippet(content, terms);
          }
        } catch (_) {
          // A corrupt or unsupported document should not abort other results.
        }
      }
      if (sources.isNotEmpty) {
        hits.add(
          _SearchHit(
            item: item,
            attachment: attachment,
            matchSource: sources.join(' + '),
            snippet: snippet.isEmpty ? attachment.name : snippet,
          ),
        );
      }
    }
  }
  return hits;
}

class AdvancedSearchPage extends StatefulWidget {
  const AdvancedSearchPage({
    super.key,
    required this.controller,
    required this.text,
    required this.limits,
    this.initialOptions = const AdvancedSearchOptions(),
    this.onOptionsChanged,
  });

  final VaultController controller;
  final AppText text;
  final TransferLimits limits;
  final AdvancedSearchOptions initialOptions;
  final ValueChanged<AdvancedSearchOptions>? onOptionsChanged;

  @override
  State<AdvancedSearchPage> createState() => _AdvancedSearchPageState();
}

class _AdvancedSearchPageState extends State<AdvancedSearchPage> {
  final query = TextEditingController();
  late AdvancedSearchOptions options;
  List<_SearchHit> hits = const [];
  bool searching = false;
  int searchGeneration = 0;

  @override
  void initState() {
    super.initState();
    options = widget.initialOptions;
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  void _updateOptions(AdvancedSearchOptions value) {
    setState(() => options = value);
    widget.onOptionsChanged?.call(value);
  }

  Future<void> runSearch() async {
    final generation = ++searchGeneration;
    setState(() => searching = true);
    final results = await _performAdvancedSearch(
      controller: widget.controller,
      query: query.text,
      options: options,
      limits: widget.limits,
    );
    if (!mounted || generation != searchGeneration) return;
    setState(() {
      hits = results;
      searching = false;
    });
  }

  Future<void> openHit(_SearchHit hit) async {
    if (hit.attachment != null) {
      await showDialog<void>(
        context: context,
        builder: (_) => AttachmentPreviewDialog(
          controller: widget.controller,
          itemId: hit.item.id,
          attachment: hit.attachment!,
          text: widget.text,
          limits: widget.limits,
        ),
      );
      return;
    }
    final updated = await showPasswordEditor(
      context,
      text: widget.text,
      item: hit.item,
    );
    if (updated != null) {
      await widget.controller.update(updated);
      await runSearch();
    }
  }

  Widget _option(String label, bool value, ValueChanged<bool?> onChanged) =>
      CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: value,
        onChanged: searching ? null : onChanged,
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.text.advancedSearch)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
        children: [
          TextField(
            controller: query,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => runSearch(),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (query.text.isNotEmpty)
                    IconButton(
                      tooltip: widget.text.clearSearch,
                      onPressed: searching
                          ? null
                          : () {
                              query.clear();
                              setState(() => hits = const []);
                            },
                      icon: const Icon(Icons.clear_rounded),
                    ),
                  IconButton(
                    tooltip: widget.text.search,
                    onPressed: searching ? null : runSearch,
                    icon: const Icon(Icons.arrow_forward_rounded),
                  ),
                ],
              ),
              hintText: widget.text.searchHintAdvanced,
            ),
          ),
          const SizedBox(height: 12),
          ExpansionTile(
            initiallyExpanded: true,
            leading: const Icon(Icons.tune_rounded),
            title: Text(widget.text.advancedSearch),
            children: [
              _option(
                widget.text.searchPasswords,
                options.passwords,
                (value) =>
                    _updateOptions(options.copyWith(passwords: value ?? false)),
              ),
              _option(
                widget.text.searchAttachments,
                options.attachments,
                (value) => _updateOptions(
                  options.copyWith(attachments: value ?? false),
                ),
              ),
              _option(
                widget.text.searchContent,
                options.content,
                (value) =>
                    _updateOptions(options.copyWith(content: value ?? false)),
              ),
              _option(
                widget.text.searchNotes,
                options.notes,
                (value) =>
                    _updateOptions(options.copyWith(notes: value ?? false)),
              ),
              _option(
                widget.text.favoritesOnly,
                options.favoritesOnly,
                (value) => _updateOptions(
                  options.copyWith(favoritesOnly: value ?? false),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  widget.text.searchContentHint,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (searching)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: CircularProgressIndicator(),
              ),
            )
          else if (query.text.trim().isNotEmpty && hits.isEmpty)
            _EmptyState(
              icon: Icons.search_off_rounded,
              title: widget.text.searchNoResults,
              message: widget.text.searchContentHint,
            )
          else
            for (final hit in hits)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: _SettingsIconBadge(
                    icon: hit.attachment == null
                        ? Icons.key_rounded
                        : _attachmentVisual(hit.attachment!.name, context).icon,
                    color: hit.attachment == null
                        ? Theme.of(context).colorScheme.primary
                        : _attachmentVisual(
                            hit.attachment!.name,
                            context,
                          ).color,
                  ),
                  title: Text(
                    hit.attachment?.name ?? hit.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${hit.attachment == null ? hit.item.username : hit.item.title} · ${widget.text.searchMatchSource(hit.matchSource)}\n${hit.snippet}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => openHit(hit),
                ),
              ),
        ],
      ),
    );
  }
}

Future<void> _exportSelectedAttachmentsAsZip({
  required BuildContext context,
  required VaultController controller,
  required AppText text,
  required TransferLimits limits,
  required Iterable<({VaultItem item, VaultAttachment attachment})> entries,
}) async {
  final selectedEntries = entries.toList();
  if (selectedEntries.isEmpty) return;
  Uri? destination;
  final outcome = await runBlockingProgress(
    context,
    text.export,
    text.exportingSnapshotHint,
    () async {
      final archive = aes_archive.Archive();
      for (final entry in selectedEntries) {
        final bytes = await controller.readAttachment(entry.attachment.id);
        if (bytes.length > limits.exportBytes) {
          throw const FormatException();
        }
        final safeName = '${entry.item.title}_${entry.attachment.name}'
            .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        archive.add(aes_archive.ArchiveFile.bytes(safeName, bytes));
      }
      final encoded = aes_archive.ZipEncoder().encodeBytes(archive);
      destination = await FilePicker.saveFile(
        fileName:
            'emblem-vault-documents-${DateTime.now().millisecondsSinceEpoch}.zip',
        bytes: Uint8List.fromList(encoded),
        mimeType: 'application/zip',
      );
    },
  );
  if (!context.mounted) return;
  final message = switch (outcome) {
    ProgressOutcome.completed =>
      destination == null
          ? text.selectedAttachmentsExportCanceled
          : text.selectedAttachmentsExported,
    ProgressOutcome.canceled => text.selectedAttachmentsExportCanceled,
    ProgressOutcome.failed => text.selectedAttachmentsExportFailed,
  };
  showOperationMessage(context, message);
}

Future<void> _confirmAndDeleteAttachment({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
  required VaultAttachment attachment,
  required AppText text,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(text.deleteAttachment),
      content: Text(text.deleteAttachmentConfirm(attachment.name)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(text.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(text.delete),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  try {
    await controller.removeAttachment(item.id, attachment.id);
    if (context.mounted) showOperationMessage(context, text.attachmentDeleted);
  } catch (_) {
    if (context.mounted) {
      showOperationMessage(context, text.attachmentDeleteFailed);
    }
  }
}

class DocumentsPage extends StatefulWidget {
  const DocumentsPage({
    super.key,
    required this.controller,
    required this.text,
    required this.limits,
    required this.searchOptions,
    required this.onSearchOptionsChanged,
  });

  final VaultController controller;
  final AppText text;
  final TransferLimits limits;
  final AdvancedSearchOptions searchOptions;
  final ValueChanged<AdvancedSearchOptions> onSearchOptionsChanged;

  @override
  State<DocumentsPage> createState() => _DocumentsPageState();
}

class _DocumentsPageState extends State<DocumentsPage> {
  final queryController = TextEditingController();
  String query = '';
  List<_SearchHit> hits = const [];
  bool searching = false;
  int searchGeneration = 0;
  String documentSort = 'nameAsc';
  final selectedIds = <String>{};
  bool bulkBusy = false;

  @override
  void dispose() {
    queryController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DocumentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchOptions != widget.searchOptions && query.isNotEmpty) {
      _runSearch();
    }
  }

  Future<void> _runSearch() async {
    final generation = ++searchGeneration;
    if (query.trim().isEmpty) {
      if (mounted) setState(() => hits = const []);
      return;
    }
    setState(() => searching = true);
    final results = await _performAdvancedSearch(
      controller: widget.controller,
      query: query,
      options: widget.searchOptions,
      limits: widget.limits,
    );
    if (!mounted || generation != searchGeneration) return;
    setState(() {
      hits = results.where((hit) => hit.attachment != null).toList();
      searching = false;
    });
  }

  Future<void> _bulkDelete(
    List<({VaultItem item, VaultAttachment attachment})> entries,
  ) async {
    final selected = entries
        .where((entry) => selectedIds.contains(entry.attachment.id))
        .toList();
    if (selected.isEmpty || bulkBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(widget.text.deleteSelectedAttachments),
        content: Text(widget.text.selectedAttachments(selected.length)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(widget.text.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(widget.text.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => bulkBusy = true);
    try {
      final grouped = <String, List<String>>{};
      for (final entry in selected) {
        (grouped[entry.item.id] ??= []).add(entry.attachment.id);
      }
      for (final group in grouped.entries) {
        await widget.controller.removeAttachments(group.key, group.value);
      }
      if (mounted) setState(selectedIds.clear);
    } catch (_) {
      if (mounted) {
        showOperationMessage(context, widget.text.attachmentDeleteFailed);
      }
    } finally {
      if (mounted) setState(() => bulkBusy = false);
    }
  }

  Future<void> _bulkExport(
    List<({VaultItem item, VaultAttachment attachment})> entries,
  ) async {
    final selected = entries
        .where((entry) => selectedIds.contains(entry.attachment.id))
        .toList();
    if (selected.isEmpty || bulkBusy) return;
    setState(() => bulkBusy = true);
    try {
      await _exportSelectedAttachmentsAsZip(
        context: context,
        controller: widget.controller,
        text: widget.text,
        limits: widget.limits,
        entries: selected,
      );
    } finally {
      if (mounted) setState(() => bulkBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final text = widget.text;
    final limits = widget.limits;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final entries = [
          for (final item in controller.items)
            for (final attachment in item.attachments)
              (item: item, attachment: attachment),
        ];
        final visibleEntries = query.trim().isEmpty
            ? entries
            : [
                for (final hit in hits)
                  (item: hit.item, attachment: hit.attachment!),
              ];
        final sortedEntries = [...visibleEntries];
        selectedIds.removeWhere(
          (id) => !entries.any((entry) => entry.attachment.id == id),
        );
        sortedEntries.sort((left, right) {
          final leftName = left.attachment.name.toLowerCase();
          final rightName = right.attachment.name.toLowerCase();
          final leftType = leftName.contains('.')
              ? leftName.substring(leftName.lastIndexOf('.') + 1)
              : '';
          final rightType = rightName.contains('.')
              ? rightName.substring(rightName.lastIndexOf('.') + 1)
              : '';
          final result = switch (documentSort) {
            'nameDesc' => rightName.compareTo(leftName),
            'sizeAsc' => left.attachment.size.compareTo(right.attachment.size),
            'sizeDesc' => right.attachment.size.compareTo(left.attachment.size),
            'oldest' =>
              (left.attachment.createdAt ?? _legacyAttachmentDate).compareTo(
                right.attachment.createdAt ?? _legacyAttachmentDate,
              ),
            'newest' =>
              (right.attachment.createdAt ?? _legacyAttachmentDate).compareTo(
                left.attachment.createdAt ?? _legacyAttachmentDate,
              ),
            'type' =>
              leftType == rightType
                  ? leftName.compareTo(rightName)
                  : leftType.compareTo(rightType),
            _ => leftName.compareTo(rightName),
          };
          return result == 0
              ? left.attachment.id.compareTo(right.attachment.id)
              : result;
        });
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
          children: [
            Text(
              text.documents,
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              text.dashboardSubtitle,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: queryController,
              onChanged: (value) {
                setState(() => query = value);
                _runSearch();
              },
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (query.isNotEmpty)
                      IconButton(
                        tooltip: text.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: searching
                            ? null
                            : () {
                                queryController.clear();
                                setState(() {
                                  query = '';
                                  hits = const [];
                                });
                              },
                      ),
                    IconButton(
                      tooltip: text.advancedSearch,
                      icon: const Icon(Icons.tune_rounded),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => AdvancedSearchPage(
                            controller: controller,
                            text: text,
                            limits: limits,
                            initialOptions: widget.searchOptions,
                            onOptionsChanged: widget.onSearchOptionsChanged,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                hintText: text.searchHintAdvanced,
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: documentSort,
                  isDense: true,
                  icon: const Icon(Icons.swap_vert_rounded),
                  onChanged: (value) {
                    if (value != null) setState(() => documentSort = value);
                  },
                  selectedItemBuilder: (_) => [
                    for (final _ in [
                      'nameAsc',
                      'nameDesc',
                      'sizeAsc',
                      'sizeDesc',
                      'oldest',
                      'newest',
                      'type',
                    ])
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.sort_rounded, size: 18),
                          const SizedBox(width: 6),
                          Text(text.sortDocuments),
                        ],
                      ),
                  ],
                  items: [
                    DropdownMenuItem(
                      value: 'nameAsc',
                      child: Text(text.sortNameAsc),
                    ),
                    DropdownMenuItem(
                      value: 'nameDesc',
                      child: Text(text.sortNameDesc),
                    ),
                    DropdownMenuItem(
                      value: 'sizeAsc',
                      child: Text(text.sortSizeAsc),
                    ),
                    DropdownMenuItem(
                      value: 'sizeDesc',
                      child: Text(text.sortSizeDesc),
                    ),
                    DropdownMenuItem(
                      value: 'oldest',
                      child: Text(text.sortOldest),
                    ),
                    DropdownMenuItem(
                      value: 'newest',
                      child: Text(text.sortNewest),
                    ),
                    DropdownMenuItem(value: 'type', child: Text(text.sortType)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (selectedIds.isNotEmpty)
              Card(
                margin: const EdgeInsets.only(bottom: 4),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline_rounded,
                            size: 18,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              text.selectedAttachments(selectedIds.length),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: bulkBusy
                                  ? null
                                  : () => _bulkExport(entries),
                              icon: const Icon(
                                Icons.archive_outlined,
                                size: 18,
                              ),
                              label: Text(text.export),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: bulkBusy
                                  ? null
                                  : () => _bulkDelete(entries),
                              icon: const Icon(
                                Icons.delete_sweep_outlined,
                                size: 18,
                              ),
                              label: Text(text.delete),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            if (entries.isEmpty && query.trim().isEmpty)
              _EmptyState(
                icon: Icons.description_outlined,
                title: text.noDocuments,
                message: text.noDocumentsHint,
              )
            else if (query.trim().isNotEmpty && searching)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (query.trim().isNotEmpty && visibleEntries.isEmpty)
              _EmptyState(
                icon: Icons.search_off_rounded,
                title: text.searchNoResults,
                message: text.searchContentHint,
              ),
            for (final entry in sortedEntries)
              Builder(
                builder: (context) {
                  final visual = _attachmentVisual(
                    entry.attachment.name,
                    context,
                  );
                  final scheme = Theme.of(context).colorScheme;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      leading: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: selectedIds.contains(entry.attachment.id),
                            onChanged: bulkBusy
                                ? null
                                : (value) => setState(() {
                                    if (value == true) {
                                      selectedIds.add(entry.attachment.id);
                                    } else {
                                      selectedIds.remove(entry.attachment.id);
                                    }
                                  }),
                          ),
                          _SettingsIconBadge(
                            icon: visual.icon,
                            color: visual.color,
                            size: 44,
                            iconSize: 22,
                          ),
                        ],
                      ),
                      title: Text(
                        entry.attachment.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      subtitle: Text(
                        '${entry.item.title} · ${formatFileSize(entry.attachment.size)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: text.deleteAttachment,
                            onPressed: () => _confirmAndDeleteAttachment(
                              context: context,
                              controller: controller,
                              item: entry.item,
                              attachment: entry.attachment,
                              text: text,
                            ),
                            icon: const Icon(Icons.delete_outline_rounded),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      onTap: () => showDialog<void>(
                        context: context,
                        builder: (_) => AttachmentPreviewDialog(
                          controller: controller,
                          itemId: entry.item.id,
                          attachment: entry.attachment,
                          text: text,
                          limits: limits,
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

class FavoritesPage extends StatelessWidget {
  const FavoritesPage({
    super.key,
    required this.controller,
    required this.text,
    required this.limits,
  });
  final VaultController controller;
  final AppText text;
  final TransferLimits limits;
  @override
  Widget build(BuildContext context) {
    final favorites = controller.items.where((item) => item.favorite).toList();
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => favorites.isEmpty
          ? _EmptyState(
              icon: Icons.star_outline_rounded,
              title: text.noFavorites,
              message: text.favoritesHint,
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
              children: [
                Text(
                  text.favorites,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 16),
                for (final item in favorites)
                  _ItemTile(
                    controller: controller,
                    item: item,
                    text: text,
                    limits: limits,
                  ),
              ],
            ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.text,
    required this.language,
    required this.themeMode,
    required this.limits,
    required this.autoLockPolicy,
    required this.onLanguageChanged,
    required this.onThemeChanged,
    required this.onLimitsChanged,
    required this.onAutoLockPolicyChanged,
    required this.advancedSecurity,
    required this.onAdvancedSecurityChanged,
    required this.onSnapshotSettingsRestored,
  });
  final VaultController controller;
  final AppText text;
  final AppLanguage language;
  final ThemeMode themeMode;
  final TransferLimits limits;
  final AutoLockPolicy autoLockPolicy;
  final ValueChanged<AppLanguage> onLanguageChanged;
  final ValueChanged<ThemeMode> onThemeChanged;
  final ValueChanged<TransferLimits> onLimitsChanged;
  final ValueChanged<AutoLockPolicy> onAutoLockPolicyChanged;
  final bool advancedSecurity;
  final ValueChanged<bool> onAdvancedSecurityChanged;
  final ValueChanged<VaultSnapshotSettings> onSnapshotSettingsRestored;

  Future<bool> _reauthenticate(BuildContext context) async {
    final masterPassword = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordPromptDialog(
        title: text.masterPassword,
        confirmLabel: text.confirm,
        cancelLabel: text.cancel,
        validate: (value) async {
          try {
            await controller.verifyMasterPassword(value);
            return null;
          } catch (_) {
            return text.unableToUnlock;
          }
        },
      ),
    );
    if (masterPassword == null || masterPassword.isEmpty || !context.mounted) {
      return false;
    }
    String? totpCode;
    if (await controller.totpEnabled) {
      if (!context.mounted) return false;
      totpCode = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _TotpCodeDialog(
          text: text,
          title: text.twoStepAuth,
          labelText: text.twoStepCode,
          keyboardType: TextInputType.number,
          validate: (value) async {
            final valid = await controller.verifyCurrentTotpCode(value);
            return valid ? null : text.twoStepRetryHint;
          },
        ),
      );
      if (totpCode == null || totpCode.isEmpty || !context.mounted) {
        return false;
      }
    }
    try {
      await controller.reauthenticate(masterPassword, totpCode: totpCode);
      return true;
    } catch (_) {
      if (context.mounted) showOperationMessage(context, text.unableToUnlock);
      return false;
    }
  }

  Future<bool> configureAdvancedSecurity(
    BuildContext context,
    bool enabled,
  ) async {
    if (!context.mounted) return false;
    if (enabled) {
      var accepted = false;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AdvancedSecurityDialog(
          text: text,
          onAccepted: () {
            accepted = true;
            Navigator.pop(dialogContext);
          },
        ),
      );
      if (!accepted || !context.mounted) return false;

      final totpEnabled = await controller.totpEnabled;
      if (!context.mounted) return false;
      if (!totpEnabled) {
        final configured = await controller.totpConfigured;
        if (!context.mounted) return false;
        final masterPassword = await showDialog<String>(
          context: context,
          builder: (_) => _PasswordPromptDialog(
            title: text.masterPassword,
            confirmLabel: text.confirm,
            cancelLabel: text.cancel,
            validate: (value) async {
              try {
                await controller.verifyMasterPassword(value);
                return null;
              } catch (_) {
                return text.unableToUnlock;
              }
            },
          ),
        );
        if (masterPassword == null ||
            masterPassword.isEmpty ||
            !context.mounted) {
          return false;
        }
        if (configured) {
          final createNew = await chooseTotpEnrollment(context);
          if (createNew == null || !context.mounted) return false;
          if (createNew) {
            return setupNewTotpEnrollment(
              context,
              masterPassword,
              onEnabled: () => onAdvancedSecurityChanged(true),
            );
          }
          final code = await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _TotpCodeDialog(
              text: text,
              title: text.twoStepAuth,
              labelText: text.twoStepCode,
              keyboardType: TextInputType.number,
              validate: (value) async {
                final valid = await controller.verifyConfiguredTotpCode(value);
                return valid ? null : text.twoStepRetryHint;
              },
            ),
          );
          if (code == null || code.isEmpty || !context.mounted) return false;
          try {
            await controller.enableExistingTotp(masterPassword, code);
            onAdvancedSecurityChanged(true);
            if (context.mounted) {
              showOperationMessage(context, text.twoStepEnabled);
            }
            return true;
          } catch (_) {
            if (context.mounted) {
              showOperationMessage(context, text.twoStepFailed);
            }
            return false;
          }
        }
        return setupNewTotpEnrollment(
          context,
          masterPassword,
          onEnabled: () => onAdvancedSecurityChanged(true),
        );
      }
    }

    if (!context.mounted) return false;
    final authenticated = await _reauthenticate(context);
    if (authenticated && context.mounted) {
      onAdvancedSecurityChanged(enabled);
    }
    return authenticated;
  }

  Future<void> exportSnapshot(BuildContext context) async {
    VaultSnapshotSettings? snapshotSettings;
    try {
      final preferences = await loadUserPreferences();
      snapshotSettings = VaultSnapshotSettings(
        preferences: preferences,
        limits: limits,
        autoLockPolicy: autoLockPolicy,
      );
    } catch (_) {
      snapshotSettings = null;
    }
    var stage = 'master password';
    try {
      String? totpCode;
      String? masterPassword;
      if (!context.mounted) return;
      final masterPasswordPrompt = await showDialog<String>(
        context: context,
        builder: (_) => _PasswordPromptDialog(
          title: text.masterPassword,
          confirmLabel: text.unlock,
          cancelLabel: text.cancel,
          validate: (value) async {
            try {
              await controller.verifyMasterPassword(value);
              return null;
            } catch (_) {
              return text.snapshotMasterPasswordInvalid;
            }
          },
        ),
      );
      if (masterPasswordPrompt == null ||
          masterPasswordPrompt.isEmpty ||
          !context.mounted) {
        return;
      }
      masterPassword = masterPasswordPrompt;
      try {
        await controller.verifyMasterPassword(masterPassword);
      } catch (_) {
        if (context.mounted) {
          showOperationMessage(context, text.snapshotMasterPasswordInvalid);
        }
        return;
      }
      if (!context.mounted) return;
      stage = 'ZIP password';
      final zipPassword = await showDialog<String>(
        context: context,
        builder: (_) => _SnapshotBundlePasswordDialog(text: text),
      );
      if (zipPassword == null || !context.mounted) return;
      List<int>? authorizedTotpFactor;
      stage = 'Authenticator code';
      if (await controller.totpEnabled) {
        if (!context.mounted) return;
        totpCode = await showDialog<String>(
          context: context,
          builder: (_) => _TotpCodeDialog(
            text: text,
            title: text.twoStepAuth,
            validate: (value) async {
              authorizedTotpFactor = await controller
                  .authorizeCurrentTotpFactor(value);
              return authorizedTotpFactor == null
                  ? text.twoStepRetryHint
                  : null;
            },
          ),
        );
        if (totpCode == null || totpCode.isEmpty || !context.mounted) return;
      }
      if (!context.mounted) return;
      Uri? destination;
      VaultSnapshotExport? snapshotExport;
      Object? exportFailure;
      stage = 'snapshot encode and save';
      final outcome = await runBlockingProgress(
        context,
        text.exportingSnapshot,
        text.exportingSnapshotHint,
        () async {
          try {
            snapshotExport = await controller.exportSnapshotBundle(
              totpCode: totpCode,
              masterPassword: masterPassword,
              advancedSecurity: advancedSecurity,
              settings: snapshotSettings,
              authorizedTotpFactor: authorizedTotpFactor,
            );
            final bundleInput = <String, Object?>{
              'snapshotBytes': List<int>.from(snapshotExport!.bytes),
              'recoveryCode': snapshotExport!.recoveryCode,
              'password': zipPassword.isEmpty ? null : zipPassword,
            };
            final bundleBytes = await foundation.compute(
              _encodeSnapshotBundleInIsolate,
              bundleInput,
            );
            destination = await FilePicker.saveFile(
              fileName: advancedSecurity
                  ? advancedSnapshotBundleFileName()
                  : snapshotBundleFileName(),
              bytes: Uint8List.fromList(bundleBytes),
              mimeType: 'application/zip',
            );
          } catch (error) {
            exportFailure = error;
            rethrow;
          }
        },
      );
      if (!context.mounted) return;
      if (outcome == ProgressOutcome.failed) {
        await showSnapshotFailureDetails(
          context,
          text,
          stage,
          exportFailure ??
              const SnapshotFileException('Unknown snapshot failure'),
        );
      } else {
        final message = switch (outcome) {
          ProgressOutcome.completed =>
            destination == null
                ? text.snapshotExportCanceled
                : text.snapshotExported,
          ProgressOutcome.canceled => text.snapshotExportCanceled,
          ProgressOutcome.failed => text.snapshotFailed,
        };
        showOperationMessage(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        await showSnapshotFailureDetails(context, text, stage, error);
      }
    }
  }

  Future<void> importSnapshot(BuildContext context) async {
    PlatformFile? selectedFile;
    var stage = 'file picker';
    try {
      selectedFile = await FilePicker.pickFile(type: FileType.any);
      if (selectedFile == null) return;
      final file = selectedFile;
      if (!context.mounted) return;
      SnapshotImportPayload imported;
      stage = 'ZIP/EVSN read and decode';
      try {
        imported = await readSnapshotImportWithProgress(context, text, file);
      } on SnapshotBundlePasswordRequired {
        if (!context.mounted) return;
        final bundlePassword = await showDialog<String>(
          context: context,
          builder: (_) => _PasswordPromptDialog(
            title: text.snapshotBundlePasswordRequired,
            confirmLabel: text.unlock,
            cancelLabel: text.cancel,
            validate: (value) async {
              try {
                await readSnapshotImportWithProgress(
                  context,
                  text,
                  file,
                  bundlePassword: value,
                );
                return null;
              } catch (_) {
                return text.snapshotBundlePasswordInvalid;
              }
            },
          ),
        );
        if (bundlePassword == null || !context.mounted) return;
        imported = await readSnapshotImportWithProgress(
          context,
          text,
          file,
          bundlePassword: bundlePassword,
        );
      }
      final snapshotBytes = imported.snapshotBytes;
      final bundledRecoveryCode = imported.recoveryCode;
      stage = 'snapshot master password';
      if (!context.mounted) return;
      final password = await showDialog<String>(
        context: context,
        builder: (_) => _PasswordPromptDialog(
          title: text.snapshotPasswordPrompt(file.name),
          confirmLabel: text.unlock,
          cancelLabel: text.cancel,
          validate: (value) async {
            try {
              await controller.verifySnapshotMasterPassword(
                snapshotBytes,
                value,
              );
              return null;
            } catch (_) {
              return text.snapshotMasterPasswordInvalid;
            }
          },
        ),
      );
      if (password == null || password.isEmpty) return;
      if (!context.mounted) return;
      final snapshot = await readSnapshotMetadata(snapshotBytes);
      try {
        await controller.verifySnapshotMasterPassword(snapshotBytes, password);
      } catch (_) {
        if (context.mounted) {
          showOperationMessage(context, text.snapshotMasterPasswordInvalid);
        }
        return;
      }
      String? recoveryCode = bundledRecoveryCode;
      stage = 'snapshot recovery metadata';
      if (snapshot.securityProfile == 'advanced' && recoveryCode == null) {
        if (!context.mounted) return;
        recoveryCode = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) =>
              _SnapshotRecoveryDialog(text: text, fileName: file.name),
        );
        if (recoveryCode == null || recoveryCode.isEmpty) {
          if (context.mounted) {
            showOperationMessage(context, text.snapshotRecoveryMissing);
          }
          return;
        }
        if (!context.mounted) return;
      }
      final activeContext = context;
      if (!activeContext.mounted) return;
      stage = 'Authenticator code and restore';
      final restored = await restoreSnapshotWithTotpRetry(
        context: context,
        text: text,
        snapshot: snapshot,
        validateTotp: (value) async {
          final valid = await controller.verifySnapshotTotpCode(
            snapshotBytes,
            password,
            value,
          );
          return valid ? null : text.twoStepRetryHint;
        },
        restore: (totpCode) => controller.restoreSnapshot(
          snapshotBytes,
          password,
          totpCode: totpCode,
          recoveryCode: recoveryCode,
          onSettingsRestored: onSnapshotSettingsRestored,
        ),
      );
      if (context.mounted) {
        showOperationMessage(
          context,
          restored
              ? text.snapshotRestored
              : text.snapshotPasswordOrInvalidFile(file.name),
        );
      }
    } catch (error) {
      if (context.mounted) {
        await showSnapshotFailureDetails(context, text, stage, error);
      }
    }
  }

  Future<void> changePassword(BuildContext context) async {
    final values = await showDialog<List<String>>(
      context: context,
      builder: (_) => _ChangePasswordDialog(text: text),
    );
    if (values == null) {
      return;
    }
    if (values[1] != values[2]) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(text.passwordMismatch)));
      }
      return;
    }
    if (!context.mounted) return;
    String? totpCode;
    if (await controller.totpEnabled) {
      try {
        await controller.verifyMasterPassword(values[0]);
      } catch (_) {
        if (context.mounted) {
          showOperationMessage(context, text.unableToUnlock);
        }
        return;
      }
      if (!context.mounted) return;
      totpCode = await showDialog<String>(
        context: context,
        builder: (_) => _TotpCodeDialog(
          text: text,
          title: text.twoStepAuth,
          validate: (value) async {
            final valid = await controller.verifyCurrentTotpCode(value);
            return valid ? null : text.twoStepRetryHint;
          },
        ),
      );
      if (totpCode == null || totpCode.isEmpty || !context.mounted) return;
    }
    if (!context.mounted) return;
    try {
      final outcome = await runTransferWithProgress(
        context,
        text,
        (cancellation, onProgress) => controller.changeMasterPassword(
          values[0],
          values[1],
          totpCode: totpCode,
          cancellation: cancellation,
          onProgress: onProgress,
        ),
      );
      if (!context.mounted) return;
      showOperationMessage(context, switch (outcome) {
        ProgressOutcome.completed => text.passwordChanged,
        ProgressOutcome.canceled => text.passwordChangeCanceled,
        ProgressOutcome.failed => text.passwordChangeFailed,
      });
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.passwordChangeFailed);
      }
    }
  }

  Future<void> regenerateRecoveryCodes(BuildContext context) async {
    final masterPassword = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordPromptDialog(
        title: text.masterPassword,
        confirmLabel: text.confirm,
        cancelLabel: text.cancel,
        validate: (value) async {
          try {
            await controller.verifyMasterPassword(value);
            return null;
          } catch (_) {
            return text.unableToUnlock;
          }
        },
      ),
    );
    if (masterPassword == null || masterPassword.isEmpty || !context.mounted) {
      return;
    }
    try {
      await controller.verifyMasterPassword(masterPassword);
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.unableToUnlock);
      }
      return;
    }
    if (!context.mounted) return;
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _TotpCodeDialog(
        text: text,
        title: text.regenerateRecoveryCodes,
        labelText: text.twoStepAuthenticatorCodeLabel,
        helperText: text.regenerateRecoveryAuthenticatorHint,
        confirmLabel: text.confirm,
        keyboardType: TextInputType.number,
        validate: (value) async {
          final valid = await controller.verifyCurrentTotpCode(value);
          return valid ? null : text.twoStepRetryHint;
        },
      ),
    );
    if (code == null || code.isEmpty || !context.mounted) return;
    try {
      final codes = await controller.regenerateRecoveryCodes(
        masterPassword,
        code,
      );
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RecoveryCodesDialog(text: text, codes: codes),
      );
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.twoStepFailed);
      }
    }
  }

  Future<bool> setupNewTotpEnrollment(
    BuildContext context,
    String masterPassword, {
    VoidCallback? onEnabled,
  }) async {
    final setup = controller.beginTotpSetup();
    if (setup == null || !context.mounted) return false;
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _TotpSetupDialog(
        text: text,
        setup: setup,
        validate: (value) async {
          final valid = await controller.verifyTotpSetupCode(setup, value);
          return valid ? null : text.twoStepRetryHint;
        },
      ),
    );
    if (code == null || code.isEmpty || !context.mounted) return false;
    try {
      await controller.replaceTotpSetup(setup, masterPassword, code);
      onEnabled?.call();
      if (!context.mounted) return false;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            _RecoveryCodesDialog(text: text, codes: setup.recoveryCodes),
      );
      if (context.mounted) {
        showOperationMessage(context, text.twoStepEnabled);
      }
      return true;
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.twoStepFailed);
      }
      return false;
    }
  }

  Future<bool?> chooseTotpEnrollment(BuildContext context) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text(text.twoStepChooseEnrollment),
        content: Text(text.twoStepChooseEnrollmentHint),
        actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        actions: [
          SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(text.twoStepCreateNew),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(text.twoStepUseExisting),
                ),
                const SizedBox(height: 4),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(text.cancel),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> configureTotp(BuildContext context, bool enable) async {
    if (!enable && advancedSecurity) {
      final masterPassword = await showDialog<String>(
        context: context,
        builder: (_) => _PasswordPromptDialog(
          title: text.masterPassword,
          confirmLabel: text.confirm,
          cancelLabel: text.cancel,
          validate: (value) async {
            try {
              await controller.verifyMasterPassword(value);
              return null;
            } catch (_) {
              return text.unableToUnlock;
            }
          },
        ),
      );
      if (masterPassword == null ||
          masterPassword.isEmpty ||
          !context.mounted) {
        return false;
      }
      final code = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _TotpCodeDialog(
          text: text,
          title: text.twoStepDisable,
          helperText: text.twoStepDisableHint,
          confirmLabel: text.twoStepDisable,
          validate: (value) async {
            final valid = await controller.verifyCurrentTotpCode(value);
            return valid ? null : text.twoStepRetryHint;
          },
        ),
      );
      if (code == null || code.isEmpty || !context.mounted) return false;
      try {
        await controller.disableTotp(masterPassword, code);
        onAdvancedSecurityChanged(false);
        if (context.mounted) {
          showOperationMessage(context, text.twoStepDisabled);
        }
        return true;
      } catch (_) {
        if (context.mounted) showOperationMessage(context, text.twoStepFailed);
        return false;
      }
    }

    final masterPassword = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordPromptDialog(
        title: text.masterPassword,
        confirmLabel: text.confirm,
        cancelLabel: text.cancel,
        validate: (value) async {
          try {
            await controller.verifyMasterPassword(value);
            return null;
          } catch (_) {
            return text.unableToUnlock;
          }
        },
      ),
    );
    if (masterPassword == null || masterPassword.isEmpty || !context.mounted) {
      return false;
    }
    try {
      await controller.verifyMasterPassword(masterPassword);
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.unableToUnlock);
      }
      return false;
    }
    if (!context.mounted) return false;

    if (enable) {
      final configured = await controller.totpConfigured;
      if (!context.mounted) return false;
      if (configured) {
        final createNew = await chooseTotpEnrollment(context);
        if (createNew == null || !context.mounted) return false;
        if (createNew) {
          return setupNewTotpEnrollment(context, masterPassword);
        }
        final code = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _TotpCodeDialog(
            text: text,
            title: text.twoStepAuth,
            labelText: text.twoStepCode,
            keyboardType: TextInputType.number,
            validate: (value) async {
              final valid = await controller.verifyConfiguredTotpCode(value);
              return valid ? null : text.twoStepRetryHint;
            },
          ),
        );
        if (code == null || code.isEmpty || !context.mounted) return false;
        try {
          await controller.enableExistingTotp(masterPassword, code);
          if (context.mounted) {
            showOperationMessage(context, text.twoStepEnabled);
          }
          return true;
        } catch (_) {
          if (context.mounted) {
            showOperationMessage(context, text.twoStepFailed);
          }
          return false;
        }
      }
      return setupNewTotpEnrollment(context, masterPassword);
    }

    final code = await showDialog<String>(
      context: context,
      builder: (_) => _TotpCodeDialog(
        text: text,
        title: text.twoStepDisable,
        helperText: text.twoStepDisableHint,
        confirmLabel: text.twoStepDisable,
        validate: (value) async {
          final valid = await controller.verifyCurrentTotpCode(value);
          return valid ? null : text.twoStepRetryHint;
        },
      ),
    );
    if (code == null || code.isEmpty || !context.mounted) return false;
    try {
      await controller.disableTotp(masterPassword, code);
      if (context.mounted) showOperationMessage(context, text.twoStepDisabled);
      return true;
    } catch (_) {
      if (context.mounted) showOperationMessage(context, text.twoStepFailed);
      return false;
    }
  }

  Future<void> checkForUpdates(BuildContext context) async {
    final info = await UpdateService().check();
    if (!context.mounted) return;
    if (info == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(text.noUpdates)));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(text.updateAvailable),
        content: Text('${info.version}\n\n${info.releaseNotes}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(text.cancel),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              UpdateService().open(info);
            },
            child: Text(text.updateNow),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8, top: 4),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        Text(
          text.settings,
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        _sectionLabel(context, text.appearanceSection),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: _SettingsIconBadge(
                  icon: Icons.translate_rounded,
                  color: scheme.primary,
                ),
                title: Text(text.languageLabel),
                trailing: DropdownButton<AppLanguage>(
                  value: language,
                  underline: const SizedBox.shrink(),
                  onChanged: (value) {
                    if (value != null) onLanguageChanged(value);
                  },
                  items: [
                    DropdownMenuItem(
                      value: AppLanguage.english,
                      child: Text(text.english),
                    ),
                    DropdownMenuItem(
                      value: AppLanguage.vietnamese,
                      child: Text(text.vietnamese),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: _SettingsIconBadge(
                  icon: Icons.dark_mode_outlined,
                  color: palette.imageColor,
                ),
                title: Text(text.darkMode),
                subtitle: Text(
                  themeMode == ThemeMode.dark ? text.darkMode : text.lightMode,
                ),
                value: themeMode == ThemeMode.dark,
                onChanged: (enabled) =>
                    onThemeChanged(enabled ? ThemeMode.dark : ThemeMode.light),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _sectionLabel(context, text.backupSection),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: _SettingsIconBadge(
                  icon: Icons.tune_rounded,
                  color: palette.docColor,
                ),
                title: Text(text.transferLimits),
                subtitle: Text(text.transferLimitsHint),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () async {
                  final updated = await showDialog<TransferLimits>(
                    context: context,
                    builder: (_) =>
                        TransferLimitsDialog(text: text, initial: limits),
                  );
                  if (updated != null) onLimitsChanged(updated);
                },
              ),
              const Divider(height: 1),
              ListTile(
                leading: _SettingsIconBadge(
                  icon: Icons.backup_outlined,
                  color: palette.securityAccent,
                ),
                title: Text(text.snapshot),
                subtitle: Text(text.snapshotHint),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: text.exportSnapshot,
                      icon: Icon(Icons.upload_rounded, color: scheme.primary),
                      onPressed: () => exportSnapshot(context),
                    ),
                    IconButton(
                      tooltip: text.importSnapshot,
                      icon: Icon(
                        Icons.download_rounded,
                        color: palette.securityAccent,
                      ),
                      onPressed: () => importSnapshot(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _sectionLabel(context, text.securitySection),
        Card(
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, _) => Column(
              children: [
                SwitchListTile(
                  secondary: _SettingsIconBadge(
                    icon: Icons.security_rounded,
                    color: advancedSecurity
                        ? palette.securityAccent
                        : palette.favoriteAccent,
                  ),
                  title: Text(text.advancedSecurity),
                  subtitle: Text(text.advancedSecurityHint),
                  value: advancedSecurity,
                  onChanged: (value) =>
                      configureAdvancedSecurity(context, value),
                ),
                const Divider(height: 1),
                FutureBuilder<bool>(
                  future: controller.totpEnabled,
                  builder: (context, snapshot) {
                    final enabled = snapshot.data ?? false;
                    return SwitchListTile(
                      secondary: _SettingsIconBadge(
                        icon: Icons.phonelink_lock_rounded,
                        color: palette.favoriteAccent,
                      ),
                      title: Text(text.twoStepAuth),
                      subtitle: Text(text.twoStepHint),
                      value: enabled,
                      onChanged: (value) async {
                        await configureTotp(context, value);
                      },
                    );
                  },
                ),
                FutureBuilder<bool>(
                  future: controller.totpEnabled,
                  builder: (context, snapshot) {
                    if (snapshot.data != true) return const SizedBox.shrink();
                    return FutureBuilder<int>(
                      future: controller.recoveryCodeCount,
                      builder: (context, countSnapshot) {
                        final count = countSnapshot.data;
                        if (count == null) return const SizedBox.shrink();
                        final warning = count <= 2;
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Divider(height: 1),
                            ListTile(
                              leading: _SettingsIconBadge(
                                icon: Icons.key_rounded,
                                color: warning
                                    ? scheme.error
                                    : palette.securityAccent,
                              ),
                              title: Text(text.twoStepRecoveryTitle),
                              subtitle: Text(
                                count == 0
                                    ? text.recoveryCodesExhausted
                                    : warning
                                    ? '${text.recoveryCodesRemaining(count)}\n${text.recoveryCodesWarning}'
                                    : text.recoveryCodesRemaining(count),
                                style: warning
                                    ? TextStyle(color: scheme.error)
                                    : null,
                              ),
                              trailing: IconButton(
                                tooltip: text.regenerateRecoveryCodes,
                                onPressed: () =>
                                    regenerateRecoveryCodes(context),
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                              onTap: () => regenerateRecoveryCodes(context),
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
                const Divider(height: 1),
                FutureBuilder<bool>(
                  future: controller.biometricAvailable,
                  builder: (context, supportSnapshot) => FutureBuilder<bool>(
                    future: controller.biometricEnabled,
                    builder: (context, enabledSnapshot) {
                      bool? enabledOverride;
                      return StatefulBuilder(
                        builder: (context, setLocal) {
                          final supported = supportSnapshot.data ?? false;
                          final enabled =
                              enabledOverride ??
                              (enabledSnapshot.data ?? false);
                          return SwitchListTile(
                            secondary: _SettingsIconBadge(
                              icon: Icons.fingerprint_rounded,
                              color: palette.securityAccent,
                            ),
                            title: Text(text.biometric),
                            subtitle: Text(
                              supported
                                  ? text.biometricHint
                                  : text.biometricUnavailable,
                            ),
                            value: enabled,
                            onChanged: supported
                                ? (value) async {
                                    if (value) {
                                      final success = await controller
                                          .enableBiometricUnlock();
                                      if (success) {
                                        setLocal(() => enabledOverride = true);
                                      } else if (context.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  text.biometricEnableFailed,
                                                ),
                                              ),
                                            );
                                      }
                                    } else {
                                      await controller.disableBiometricUnlock();
                                      setLocal(() => enabledOverride = false);
                                    }
                                  }
                                : null,
                          );
                        },
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _SettingsIconBadge(
                    icon: Icons.key_rounded,
                    color: palette.favoriteAccent,
                  ),
                  title: Text(text.changeMasterPassword),
                  subtitle: Text(text.masterPassword),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => changePassword(context),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _SettingsIconBadge(
                    icon: Icons.lock_clock_rounded,
                    color: palette.archiveColor,
                  ),
                  title: Text(text.autoLockTitle),
                  subtitle: Text(text.autoLockLabel(autoLockPolicy.minutes)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    final selected = await showDialog<int>(
                      context: context,
                      builder: (dialogContext) => SimpleDialog(
                        title: Text(text.autoLockTitle),
                        children: [
                          for (final minutes in AutoLockPolicy.options)
                            SimpleDialogOption(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, minutes),
                              child: Text(text.autoLockLabel(minutes)),
                            ),
                        ],
                      ),
                    );
                    if (selected != null) {
                      onAutoLockPolicyChanged(
                        AutoLockPolicy(minutes: selected),
                      );
                    }
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _SettingsIconBadge(
                    icon: Icons.system_update_rounded,
                    color: scheme.primary,
                  ),
                  title: Text(text.checkUpdates),
                  subtitle: Text(text.checkUpdatesHint),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => checkForUpdates(context),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _SettingsIconBadge(
                    icon: Icons.help_outline_rounded,
                    color: palette.docColor,
                  ),
                  title: Text(text.help),
                  subtitle: Text(text.helpSubtitle),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => HelpPage(text: text)),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _SettingsIconBadge(
                    icon: Icons.info_outline_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text(text.about),
                  subtitle: Text(text.aboutSubtitle),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => AboutPage(
                        text: text,
                        onWebsite: () => _openWebsite(context, text),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key, required this.text});

  final AppText text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    final sections = [
      (
        Icons.lock_rounded,
        scheme.primary,
        text.vault,
        text.helpVaultDescription,
      ),
      (
        Icons.key_rounded,
        palette.favoriteAccent,
        text.passwords,
        text.helpPasswordsDescription,
      ),
      (
        Icons.description_rounded,
        palette.docColor,
        text.documents,
        text.helpDocumentsDescription,
      ),
      (
        Icons.security_rounded,
        palette.securityAccent,
        text.biometric,
        text.helpBiometricDescription,
      ),
      (
        Icons.settings_rounded,
        palette.imageColor,
        text.settings,
        text.helpSettingsDescription,
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(text.help)),
      body: ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: sections.length,
        separatorBuilder: (context, index) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final section = sections[index];
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SettingsIconBadge(
                    icon: section.$1,
                    color: section.$2,
                    size: 44,
                    iconSize: 22,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          section.$3,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          section.$4,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, required this.text, required this.onWebsite});

  final AppText text;
  final VoidCallback onWebsite;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final Future<PackageInfo> packageInfo;

  @override
  void initState() {
    super.initState();
    packageInfo = PackageInfo.fromPlatform();
  }

  Future<void> checkUpdates() async {
    final info = await UpdateService().check();
    if (!mounted) return;
    if (info == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(widget.text.noUpdates)));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(widget.text.updateAvailable),
        content: Text('${info.version}\n\n${info.releaseNotes}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(widget.text.cancel),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              UpdateService().open(info);
            },
            child: Text(widget.text.updateNow),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = VaultPalette.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.text.about)),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Center(child: _BrandShieldBadge(size: 92, iconSize: 50)),
          const SizedBox(height: 20),
          Center(
            child: Text(
              widget.text.appName,
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              widget.text.aboutSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 16),
          FutureBuilder<PackageInfo>(
            future: packageInfo,
            builder: (context, snapshot) {
              final info = snapshot.data;
              return Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    info == null
                        ? widget.text.checkingUpdates
                        : widget.text.versionInfo(
                            info.version,
                            info.buildNumber,
                          ),
                    style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 18),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.text.appName,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.text.aboutDescription,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  for (final feature in widget.text.aboutFeatures)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_rounded,
                            size: 20,
                            color: palette.securityAccent,
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(feature)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: checkUpdates,
            icon: const Icon(Icons.system_update_rounded),
            label: Text(widget.text.checkUpdates),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: widget.onWebsite,
            icon: const Icon(Icons.language_rounded),
            label: Text(widget.text.emblemmodWebsite),
          ),
        ],
      ),
    );
  }
}

class _RecoveryRenewalDialog extends StatefulWidget {
  const _RecoveryRenewalDialog({required this.controller, required this.text});

  final VaultController controller;
  final AppText text;

  @override
  State<_RecoveryRenewalDialog> createState() => _RecoveryRenewalDialogState();
}

class _RecoveryRenewalDialogState extends State<_RecoveryRenewalDialog> {
  final masterPassword = TextEditingController();
  final code = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    masterPassword.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> regenerate() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final codes = await widget.controller.regenerateRecoveryCodes(
        masterPassword.text,
        code.text.trim(),
      );
      if (mounted) Navigator.pop(context, codes);
    } catch (_) {
      if (mounted) setState(() => error = widget.text.recoveryRenewalFailed);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Localizations(
      locale: const Locale('en'),
      delegates: const [
        flutter_localizations.GlobalWidgetsLocalizations.delegate,
        DefaultMaterialLocalizations.delegate,
      ],
      child: AlertDialog(
        title: Text(widget.text.recoveryRenewalTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.text.recoveryRenewalHint),
              const SizedBox(height: 14),
              TextField(
                controller: masterPassword,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: widget.text.masterPassword,
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: code,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => busy ? null : regenerate(),
                decoration: InputDecoration(
                  labelText: widget.text.twoStepCode,
                  prefixIcon: const Icon(Icons.pin_rounded),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton.icon(
            onPressed: busy ? null : regenerate,
            icon: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            label: Text(widget.text.regenerateRecoveryCodes),
          ),
        ],
      ),
    );
  }
}

class _TotpTransferDialog extends StatefulWidget {
  const _TotpTransferDialog({required this.text, required this.setup});

  final AppText text;
  final TotpSetupData setup;

  @override
  State<_TotpTransferDialog> createState() => _TotpTransferDialogState();
}

class _TotpTransferDialogState extends State<_TotpTransferDialog> {
  final recoveryCode = TextEditingController();
  final newCode = TextEditingController();

  @override
  void dispose() {
    recoveryCode.dispose();
    newCode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.twoStepTransfer),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.text.twoStepTransferHint),
              const SizedBox(height: 16),
              QrImageView(
                data: widget.setup.provisioningUri,
                size: 190,
                backgroundColor: Colors.white,
              ),
              const SizedBox(height: 8),
              SelectableText(
                widget.setup.secret,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: recoveryCode,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: widget.text.previousRecoveryCode,
                  prefixIcon: const Icon(Icons.key_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: newCode,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: widget.text.newAuthenticatorCode,
                  prefixIcon: const Icon(Icons.pin_rounded),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            TotpTransferData(
              setup: widget.setup,
              recoveryCode: recoveryCode.text.trim(),
              code: newCode.text.trim(),
            ),
          ),
          child: Text(widget.text.twoStepConfirm),
        ),
      ],
    );
  }
}

class _TotpSetupDialog extends StatefulWidget {
  const _TotpSetupDialog({
    required this.text,
    required this.setup,
    this.validate,
  });

  final AppText text;
  final TotpSetupData setup;
  final Future<String?> Function(String value)? validate;

  @override
  State<_TotpSetupDialog> createState() => _TotpSetupDialogState();
}

class _TotpSetupDialogState extends State<_TotpSetupDialog> {
  final code = TextEditingController();
  String? error;
  bool validating = false;

  Future<void> submit() async {
    if (code.text.trim().isEmpty || validating) return;
    final validate = widget.validate;
    if (validate == null) {
      if (mounted) Navigator.pop(context, code.text.trim());
      return;
    }
    setState(() {
      validating = true;
      error = null;
    });
    final validationError = await validate(code.text.trim());
    if (!mounted) return;
    if (validationError != null) {
      setState(() {
        validating = false;
        error = validationError;
      });
      return;
    }
    Navigator.pop(context, code.text.trim());
  }

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Localizations(
      locale: const Locale('en'),
      delegates: const [
        flutter_localizations.GlobalWidgetsLocalizations.delegate,
        DefaultMaterialLocalizations.delegate,
      ],
      child: AlertDialog(
        title: Text(widget.text.twoStepSetup),
        content: SizedBox(
          width: 320,
          height: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(widget.text.twoStepSetupHint),
                const SizedBox(height: 16),
                QrImageView(
                  data: widget.setup.provisioningUri,
                  size: 210,
                  backgroundColor: Colors.white,
                ),
                const SizedBox(height: 12),
                SelectableText(
                  widget.setup.secret,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: code,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: widget.text.twoStepCode,
                    helperText: error,
                    errorText: error,
                    prefixIcon: const Icon(Icons.pin_rounded),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(widget.text.cancel),
          ),
          FilledButton(
            onPressed: validating ? null : submit,
            child: Text(widget.text.twoStepConfirm),
          ),
        ],
      ),
    );
  }
}

class _RecoveryCodesDialog extends StatelessWidget {
  const _RecoveryCodesDialog({
    required this.text,
    required this.codes,
    this.titleOverride,
    this.hintOverride,
  });

  final AppText text;
  final List<String> codes;
  final String? titleOverride;
  final String? hintOverride;

  Future<void> exportCodes(BuildContext context) async {
    try {
      final destination = await FilePicker.saveFile(
        fileName: text.recoveryCodesFileName(),
        bytes: Uint8List.fromList(utf8.encode('${codes.join('\n')}\n')),
        mimeType: 'text/plain',
      );
      if (!context.mounted) return;
      showOperationMessage(
        context,
        destination == null
            ? text.recoveryCodesExportCanceled
            : text.recoveryCodesExported,
      );
    } catch (_) {
      if (context.mounted) {
        showOperationMessage(context, text.recoveryCodesExportFailed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Localizations(
      locale: const Locale('en'),
      delegates: const [
        flutter_localizations.GlobalWidgetsLocalizations.delegate,
        DefaultMaterialLocalizations.delegate,
      ],
      child: AlertDialog(
        title: Text(titleOverride ?? text.twoStepRecoveryTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(hintOverride ?? text.twoStepRecoveryHint),
              const SizedBox(height: 14),
              SelectableText(
                codes.join('\n'),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
                  height: 1.65,
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: text.exportRecoveryCodes,
            onPressed: () => exportCodes(context),
            icon: const Icon(Icons.download_rounded),
          ),
          TextButton.icon(
            onPressed: () {
              services.Clipboard.setData(
                services.ClipboardData(text: codes.join('\n')),
              );
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(text.recoveryCodesCopied)));
            },
            icon: const Icon(Icons.copy_rounded),
            label: Text(text.copy),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(text.save),
          ),
        ],
      ),
    );
  }
}

class _SnapshotRecoveryDialog extends StatefulWidget {
  const _SnapshotRecoveryDialog({required this.text, this.fileName});

  final AppText text;
  final String? fileName;

  @override
  State<_SnapshotRecoveryDialog> createState() =>
      _SnapshotRecoveryDialogState();
}

class _SnapshotRecoveryDialogState extends State<_SnapshotRecoveryDialog> {
  late final TextEditingController controller;

  @override
  void initState() {
    super.initState();
    controller = TextEditingController();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.snapshotRecoveryPrompt(widget.fileName ?? '')),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(
          labelText: widget.text.snapshotRecoveryTitle,
          prefixIcon: const Icon(Icons.key_rounded),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.text.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: Text(widget.text.confirm),
        ),
      ],
    );
  }
}

class _TotpCodeDialog extends StatefulWidget {
  const _TotpCodeDialog({
    required this.text,
    this.title,
    this.labelText,
    this.helperText,
    this.confirmLabel,
    this.keyboardType,
    this.validate,
  });

  final AppText text;
  final String? title;
  final String? labelText;
  final String? helperText;
  final String? confirmLabel;
  final TextInputType? keyboardType;
  final Future<String?> Function(String value)? validate;

  @override
  State<_TotpCodeDialog> createState() => _TotpCodeDialogState();
}

class _TotpCodeDialogState extends State<_TotpCodeDialog> {
  final code = TextEditingController();
  String? error;
  bool validating = false;

  Future<void> submit() async {
    if (code.text.trim().isEmpty || validating) return;
    final validate = widget.validate;
    if (validate == null) {
      if (mounted) Navigator.pop(context, code.text.trim());
      return;
    }
    setState(() {
      validating = true;
      error = null;
    });
    final validationError = await validate(code.text.trim());
    if (!mounted) return;
    if (validationError != null) {
      setState(() {
        validating = false;
        error = validationError;
      });
      return;
    }
    Navigator.pop(context, code.text.trim());
  }

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Localizations(
      locale: const Locale('en'),
      delegates: const [
        flutter_localizations.GlobalWidgetsLocalizations.delegate,
        DefaultMaterialLocalizations.delegate,
      ],
      child: AlertDialog(
        title: Text(widget.title ?? widget.text.twoStepAuth),
        content: TextField(
          controller: code,
          autofocus: true,
          keyboardType: widget.keyboardType,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => submit(),
          decoration: InputDecoration(
            labelText: widget.labelText ?? widget.text.twoStepCode,
            helperText:
                error ?? widget.helperText ?? widget.text.twoStepVerifyHint,
            helperMaxLines: 3,
            errorText: error,
            prefixIcon: const Icon(Icons.pin_rounded),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(widget.text.cancel),
          ),
          FilledButton(
            onPressed: validating ? null : submit,
            child: validating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.confirmLabel ?? widget.text.confirm),
          ),
        ],
      ),
    );
  }
}

class TransferLimitsDialog extends StatefulWidget {
  const TransferLimitsDialog({
    super.key,
    required this.text,
    required this.initial,
  });

  final AppText text;
  final TransferLimits initial;

  @override
  State<TransferLimitsDialog> createState() => _TransferLimitsDialogState();
}

class _TransferLimitsDialogState extends State<TransferLimitsDialog> {
  late TransferLimits limits;
  String preset = 'custom';

  @override
  void initState() {
    super.initState();
    limits = widget.initial;
  }

  void applyPreset(String value) {
    setState(() {
      preset = value;
      limits = TransferLimits.preset(value);
    });
  }

  void updateLimits(TransferLimits value) {
    setState(() {
      preset = 'custom';
      limits = value;
    });
  }

  Widget _limitSlider({
    required String label,
    required int value,
    required int max,
    required ValueChanged<int> onChanged,
  }) {
    final maxMiB = max ~/ (1024 * 1024);
    final valueMiB = (value / (1024 * 1024)).round().clamp(1, maxMiB);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text(label), Text(formatLimitBytes(value))],
        ),
        Slider(
          value: valueMiB.toDouble(),
          min: 1,
          max: maxMiB.toDouble(),
          divisions: maxMiB - 1,
          label: '$valueMiB MiB',
          onChanged: (next) => onChanged(next.round() * 1024 * 1024),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.text.transferLimits),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            children: [
              DropdownButtonFormField<String>(
                initialValue: preset,
                decoration: InputDecoration(labelText: widget.text.presetLabel),
                items: [
                  DropdownMenuItem(
                    value: 'economy',
                    child: Text(widget.text.economyPreset),
                  ),
                  DropdownMenuItem(
                    value: 'balanced',
                    child: Text(widget.text.balancedPreset),
                  ),
                  DropdownMenuItem(
                    value: 'performance',
                    child: Text(widget.text.performancePreset),
                  ),
                  const DropdownMenuItem(
                    value: 'custom',
                    child: Text('Custom'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null && value != 'custom') applyPreset(value);
                },
              ),
              const SizedBox(height: 12),
              Text(
                widget.text.transferLimitsRisk,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.text.transferLimitsCapHint,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 16),
              _limitSlider(
                label: widget.text.importLimit,
                value: limits.importBytes,
                max: TransferLimits.hardCaps.importBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(importBytes: value)),
              ),
              _limitSlider(
                label: widget.text.textLimit,
                value: limits.textPreviewBytes,
                max: TransferLimits.hardCaps.textPreviewBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(textPreviewBytes: value)),
              ),
              _limitSlider(
                label: widget.text.imageLimit,
                value: limits.imagePreviewBytes,
                max: TransferLimits.hardCaps.imagePreviewBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(imagePreviewBytes: value)),
              ),
              _limitSlider(
                label: widget.text.officeLimit,
                value: limits.officePreviewBytes,
                max: TransferLimits.hardCaps.officePreviewBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(officePreviewBytes: value)),
              ),
              _limitSlider(
                label: widget.text.pdfLimit,
                value: limits.pdfPreviewBytes,
                max: TransferLimits.hardCaps.pdfPreviewBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(pdfPreviewBytes: value)),
              ),
              _limitSlider(
                label: widget.text.archiveLimit,
                value: limits.archivePreviewBytes,
                max: TransferLimits.hardCaps.archivePreviewBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(archivePreviewBytes: value)),
              ),
              _limitSlider(
                label: widget.text.exportLimit,
                value: limits.exportBytes,
                max: TransferLimits.hardCaps.exportBytes,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(exportBytes: value)),
              ),
              _limitSlider(
                label: widget.text.imagePixels,
                value: limits.imageDecodePixels,
                max: TransferLimits.hardCaps.imageDecodePixels,
                onChanged: (value) =>
                    updateLimits(limits.copyWith(imageDecodePixels: value)),
              ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      actions: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(widget.text.cancel),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(context, limits),
                  child: Text(widget.text.save),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  preset = 'custom';
                  limits = TransferLimits.defaults;
                }),
                child: Text(widget.text.resetDefaults),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
    this.onAdd,
    this.addLabel = 'Add',
  });
  final IconData icon;
  final String title;
  final String message;
  final VoidCallback? onAdd;
  final String addLabel;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 42, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant, height: 1.45),
            ),
            if (onAdd != null) ...[
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onAdd,
                icon: const Icon(Icons.add),
                label: Text(addLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<EmblemVaultApp> createMobileApp() async {
  final storage = await createAppVaultStore();
  await storage.recover();
  final attachments = await createAppAttachmentStore();
  await attachments.recover();
  final limits = await loadTransferLimits();
  final preferences = await loadUserPreferences();
  final autoLockPolicy = await loadAutoLockPolicy();
  final secureStore = PlatformSecretStore();
  final biometric = BiometricUnlockService(
    gate: PlatformBiometricGate(),
    store: secureStore,
  );
  final totp = TotpAuthService(store: secureStore);
  return EmblemVaultApp(
    storage: storage,
    biometric: biometric,
    totp: totp,
    attachments: attachments,
    limits: limits,
    onLimitsChanged: saveTransferLimits,
    initialAutoLockPolicy: autoLockPolicy,
    onAutoLockPolicyChanged: saveAutoLockPolicy,
    initialAdvancedSecurity: preferences.advancedSecurityEnabled,
    onAdvancedSecurityChanged: (value) async {
      final current = await loadUserPreferences();
      await saveUserPreferences(
        UserPreferences(
          languageCode: current.languageCode,
          themeMode: current.themeMode,
          searchPasswords: current.searchPasswords,
          searchAttachments: current.searchAttachments,
          searchContent: current.searchContent,
          searchNotes: current.searchNotes,
          searchFavoritesOnly: current.searchFavoritesOnly,
          advancedSecurityEnabled: value,
        ),
      );
    },
    onSnapshotSettingsRestored: saveSnapshotSettings,
    initialLanguage: preferences.languageCode == 'en'
        ? AppLanguage.english
        : AppLanguage.vietnamese,
    initialThemeMode: preferences.themeMode == 'dark'
        ? ThemeMode.dark
        : ThemeMode.light,
    initialSearchOptions: AdvancedSearchOptions(
      passwords: preferences.searchPasswords,
      attachments: preferences.searchAttachments,
      content: preferences.searchContent,
      notes: preferences.searchNotes,
      favoritesOnly: preferences.searchFavoritesOnly,
    ),
    onSearchOptionsChanged: (value) async {
      final current = await loadUserPreferences();
      await saveUserPreferences(
        UserPreferences(
          languageCode: current.languageCode,
          themeMode: current.themeMode,
          searchPasswords: value.passwords,
          searchAttachments: value.attachments,
          searchContent: value.content,
          searchNotes: value.notes,
          searchFavoritesOnly: value.favoritesOnly,
          advancedSecurityEnabled: current.advancedSecurityEnabled,
        ),
      );
    },
    onLanguageChanged: (value) async {
      final current = await loadUserPreferences();
      await saveUserPreferences(
        UserPreferences(
          languageCode: value == AppLanguage.english ? 'en' : 'vi',
          themeMode: current.themeMode,
          searchPasswords: current.searchPasswords,
          searchAttachments: current.searchAttachments,
          searchContent: current.searchContent,
          searchNotes: current.searchNotes,
          searchFavoritesOnly: current.searchFavoritesOnly,
          advancedSecurityEnabled: current.advancedSecurityEnabled,
        ),
      );
    },
    onThemeModeChanged: (value) async {
      final current = await loadUserPreferences();
      await saveUserPreferences(
        UserPreferences(
          languageCode: current.languageCode,
          themeMode: value == ThemeMode.dark ? 'dark' : 'light',
          searchPasswords: current.searchPasswords,
          searchAttachments: current.searchAttachments,
          searchContent: current.searchContent,
          searchNotes: current.searchNotes,
          searchFavoritesOnly: current.searchFavoritesOnly,
          advancedSecurityEnabled: current.advancedSecurityEnabled,
        ),
      );
    },
  );
}
