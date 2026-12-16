/// Outcome report produced by a bidirectional Push + Media + Pull sync cycle.
class SyncRunReport {
  final int pushedOutboxCount;
  final int uploadedMediaCount;
  final int pulledRemoteCount;
  final int conflictsResolvedCount;
  final int failedCount;
  final DateTime completedAtUtc;
  final String? errorMessage;

  const SyncRunReport({
    required this.pushedOutboxCount,
    required this.uploadedMediaCount,
    required this.pulledRemoteCount,
    required this.conflictsResolvedCount,
    required this.failedCount,
    required this.completedAtUtc,
    this.errorMessage,
  });

  bool get hasErrors => failedCount > 0 || errorMessage != null;

  String get summaryAr {
    if (errorMessage != null) return 'تعذرت المزامنة: $errorMessage';
    if (pushedOutboxCount == 0 && uploadedMediaCount == 0 && pulledRemoteCount == 0) {
      return 'جميع البيانات متزامنة ومحدّثة بالكامل ✓';
    }
    return 'تم رفع $pushedOutboxCount سجل و$uploadedMediaCount صورة، وسحب $pulledRemoteCount تحديث'
        '${conflictsResolvedCount > 0 ? ' (حل $conflictsResolvedCount تعارض)' : ''}.';
  }
}
