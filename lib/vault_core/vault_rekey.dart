import 'vault_core.dart';

class VaultRekeyResult {
  const VaultRekeyResult({
    required this.envelope,
    required this.attachments,
    required this.session,
  });

  final List<int> envelope;
  final Map<String, List<int>> attachments;
  final VaultSession session;
}
