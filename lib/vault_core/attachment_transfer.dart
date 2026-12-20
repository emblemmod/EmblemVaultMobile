class AttachmentCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class AttachmentProgress {
  const AttachmentProgress({required this.completed, required this.total});

  final int completed;
  final int total;

  double get fraction => total <= 0 ? 0 : (completed / total).clamp(0, 1);
}
