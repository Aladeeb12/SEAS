/// Outcome report produced by a bidirectional Push + Media + Pull sync cycle.
class SyncRunReport {
  final int pushedOutboxCount;
  final int uploadedMediaCount;
  final int pulledRemoteCount;
  final int conflictsResolvedCount;
  final int failedCount;
  final int deadLetterCount;
  final int skippedOtherTenantCount;
  final DateTime completedAtUtc;
  final String? errorMessage;

  const SyncRunReport({
    required this.pushedOutboxCount,
    required this.uploadedMediaCount,
    required this.pulledRemoteCount,
    required this.conflictsResolvedCount,
    required this.failedCount,
    this.deadLetterCount = 0,
    this.skippedOtherTenantCount = 0,
    required this.completedAtUtc,
    this.errorMessage,
  });

  bool get hasErrors => failedCount > 0 || deadLetterCount > 0 || errorMessage != null;

  String get summaryAr {
    if (errorMessage != null) return 'تعذرت المزامنة: $errorMessage';
    if (pushedOutboxCount == 0 &&
        uploadedMediaCount == 0 &&
        pulledRemoteCount == 0 &&
        failedCount == 0 &&
        deadLetterCount == 0) {
      return 'جميع البيانات متزامنة ومحدّثة بالكامل ✓';
    }
    final parts = <String>[
      'تم رفع $pushedOutboxCount سجل و$uploadedMediaCount صورة، وسحب $pulledRemoteCount تحديث',
    ];
    if (conflictsResolvedCount > 0) parts.add('حل $conflictsResolvedCount تعارض');
    if (failedCount > 0) parts.add('$failedCount مؤجل لإعادة المحاولة');
    if (deadLetterCount > 0) parts.add('$deadLetterCount يحتاج مراجعة');
    return '${parts.join(' • ')}.';
  }
}
