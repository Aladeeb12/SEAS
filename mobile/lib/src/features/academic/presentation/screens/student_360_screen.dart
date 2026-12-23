import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../database/repository_providers.dart';
import '../../../omr_grading/domain/entities/submission_entity.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';
import '../../domain/entities/institutional_entities.dart';
import '../../domain/entities/student_entity.dart';

/// Unified **Student 360°** Centralized Profile Screen (Stage 3 Functional Workflow).
///
/// Aggregates live reactive streams from a single centralized [StudentEntity] record:
/// - Academic & Personal Profile + Linked Guardians (Relationships & Permissions)
/// - Attendance Summary & Records
/// - Homework & Submissions
/// - Exam Results & Scores
/// - Tuition Fee Account (Total Charged, Paid, Balance Due, Charges, Receipts)
/// - Permitted Student Notes & Announcements
class Student360Screen extends ConsumerStatefulWidget {
  final String institutionId;
  final StudentEntity student;

  const Student360Screen({
    super.key,
    required this.institutionId,
    required this.student,
  });

  @override
  ConsumerState<Student360Screen> createState() => _Student360ScreenState();
}

class _Student360ScreenState extends ConsumerState<Student360Screen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 5, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final instRepo = ref.watch(institutionalRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final subRepo = ref.watch(submissionRepositoryProvider);
    final st = widget.student;

    return Scaffold(
      appBar: AppBar(
        title: Text('${s.t("ملف الطالب 360", "Student 360")} — ${st.fullName}'),
        bottom: TabBar(
          controller: _tabCtrl,
          isScrollable: true,
          tabs: [
            Tab(icon: const Icon(Icons.person_outline), text: s.t('الملف وأولياء الأمور', 'Profile & Guardians')),
            Tab(icon: const Icon(Icons.fact_check_outlined), text: s.t('الحضور والواجبات', 'Attendance & Homework')),
            Tab(icon: const Icon(Icons.grading_outlined), text: s.t('الاختبارات والدرجات', 'Exams & Grades')),
            Tab(icon: const Icon(Icons.payments_outlined), text: s.t('الرسوم والمدفوعات', 'Tuition & Payments')),
            Tab(icon: const Icon(Icons.notes_outlined), text: s.t('الملاحظات', 'Notes')),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          // Tab 1: Profile & Linked Guardians
          StreamBuilder<List<GuardianEntity>>(
            stream: instRepo.watchGuardians(widget.institutionId),
            builder: (context, guardSnap) {
              final guardMap = {for (final g in guardSnap.data ?? const <GuardianEntity>[]) g.id: g};
              return StreamBuilder<List<StudentGuardianLinkEntity>>(
                stream: instRepo.watchStudentGuardianLinks(widget.institutionId),
                builder: (context, linkSnap) {
                  final links = (linkSnap.data ?? const <StudentGuardianLinkEntity>[])
                      .where((l) => l.studentId == st.id)
                      .toList();
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(st.fullName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                              const Divider(height: 20),
                              _kv(s.t('الرقم الأكاديمي', 'Academic #'), st.academicNumber),
                              _kv(s.t('رقم الجلوس', 'Seating #'), st.seatingNumber ?? '—'),
                              _kv(s.t('الصف / الشعبة', 'Class / Section'), st.classSection ?? '—'),
                              _kv(s.t('حالة القيد', 'Status'), st.enrollmentStatus),
                              _kv(s.t('هاتف ولي الأمر', 'Guardian Phone'), st.guardianPhone ?? '—'),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        s.t('أولياء الأمور المرتبطون (${links.length})', 'Linked Guardians (${links.length})'),
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      if (links.isEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(s.t('لا يوجد ولي أمر مرتبط بهذا الطالب بعد.', 'No guardian linked yet.')),
                          ),
                        )
                      else
                        for (final l in links)
                          Card(
                            child: ListTile(
                              leading: const CircleAvatar(child: Icon(Icons.family_restroom)),
                              title: Text(guardMap[l.guardianId]?.fullName ?? l.guardianId),
                              subtitle: Text(
                                '${l.relationshipType} • ${guardMap[l.guardianId]?.phone ?? "—"}'
                                ' • ${l.canViewResults ? s.t("عرض النتائج ✓", "Results ✓") : ""}',
                              ),
                            ),
                          ),
                    ],
                  );
                },
              );
            },
          ),

          // Tab 2: Attendance & Homework
          StreamBuilder<List<AttendanceEntryEntity>>(
            stream: pilotRepo.watchStudentApprovedAttendance(widget.institutionId, st.id),
            builder: (context, attSnap) {
              final entries = attSnap.data ?? const <AttendanceEntryEntity>[];
              final present = entries.where((e) => e.status == 'present').length;
              final absent = entries.where((e) => e.status == 'absent').length;
              final late = entries.where((e) => e.status == 'late').length;
              return StreamBuilder<List<HomeworkSubmissionEntity>>(
                stream: pilotRepo.watchStudentHomeworkSubmissions(widget.institutionId, st.id),
                builder: (context, hwSnap) {
                  final hwSubs = hwSnap.data ?? const <HomeworkSubmissionEntity>[];
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          Chip(label: Text('${s.t("حاضر", "Present")}: $present')),
                          Chip(label: Text('${s.t("غائب", "Absent")}: $absent')),
                          Chip(label: Text('${s.t("متأخر", "Late")}: $late')),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        s.t('تسليمات الواجبات (${hwSubs.length})', 'Homework Submissions (${hwSubs.length})'),
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      if (hwSubs.isEmpty)
                        Text(s.t('لا توجد تسليمات واجبات مسجلة بعد.', 'No homework submissions yet.'))
                      else
                        for (final sub in hwSubs)
                          Card(
                            child: ListTile(
                              leading: const Icon(Icons.assignment_turned_in_outlined),
                              title: Text('${s.t("الإنجاز", "Completion")}: ${sub.completionStatus}'),
                              subtitle: Text(
                                '${s.t("التقييم", "Grading")}: ${sub.gradingStatus}'
                                '${sub.awardedScore != null ? " • ${s.t("الدرجة", "Score")}: ${sub.awardedScore}" : ""}',
                              ),
                            ),
                          ),
                    ],
                  );
                },
              );
            },
          ),

          // Tab 3: Exams & Grades
          StreamBuilder<List<SubmissionEntity>>(
            stream: subRepo.watchStudentSubmissions(widget.institutionId, st.id),
            builder: (context, subSnap) {
              final subs = subSnap.data ?? const <SubmissionEntity>[];
              if (subs.isEmpty) {
                return Center(child: Text(s.t('لا توجد نتائج اختبارات مسجلة لهذا الطالب.', 'No exam results yet.')));
              }
              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: subs.length,
                itemBuilder: (context, i) {
                  final sub = subs[i];
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: sub.requiresReview
                            ? tokens.goldAccent.withAlpha(45)
                            : tokens.tealAccent.withAlpha(40),
                        child: Text(
                          '${(sub.totalMarks > 0 ? (sub.finalScore / sub.totalMarks) * 100 : 0).toStringAsFixed(0)}%',
                        ),
                      ),
                      title: Text('${s.t("الدرجة", "Score")}: ${sub.finalScore} / ${sub.totalMarks}'),
                      subtitle: Text(
                        sub.requiresReview
                            ? s.t('قيد المراجعة البشرية', 'Pending Human Review')
                            : s.t('مصحّح ✓', 'Graded ✓'),
                      ),
                    ),
                  );
                },
              );
            },
          ),

          // Tab 4: Tuition Fees Ledger (Total Charged, Paid, Balance Due, Charges, Receipts)
          StreamBuilder<List<StudentFeeAccountEntity>>(
            stream: pilotRepo.watchFeeAccounts(widget.institutionId),
            builder: (context, acctSnap) {
              final myAccts = (acctSnap.data ?? const <StudentFeeAccountEntity>[])
                  .where((a) => a.studentId == st.id)
                  .toList();
              return StreamBuilder<List<StudentFeeChargeEntity>>(
                stream: s2Repo.watchFeeCharges(widget.institutionId, studentId: st.id),
                builder: (context, chSnap) {
                  final charges = chSnap.data ?? const <StudentFeeChargeEntity>[];
                  return StreamBuilder<List<StudentFeePaymentEntity>>(
                    stream: pilotRepo.watchFeePayments(widget.institutionId, studentId: st.id),
                    builder: (context, paySnap) {
                      final payments = paySnap.data ?? const <StudentFeePaymentEntity>[];
                      return ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          for (final a in myAccts)
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Wrap(
                                  spacing: 16,
                                  runSpacing: 8,
                                  children: [
                                    _metric(s.t('إجمالي الرسوم', 'Total Charged'), '${a.totalCharged.toStringAsFixed(0)} ${a.currencyCode}'),
                                    _metric(s.t('المدفوع المعتمد', 'Verified Paid'), '${a.totalPaid.toStringAsFixed(0)} ${a.currencyCode}'),
                                    _metric(s.t('المتبقي', 'Balance Due'), '${a.balanceDue.toStringAsFixed(0)} ${a.currencyCode}'),
                                    Chip(label: Text(a.isExempted ? s.t('معفى', 'Exempted') : a.accountStatus)),
                                  ],
                                ),
                              ),
                            ),
                          const SizedBox(height: 12),
                          Text(
                            s.t('الاستحقاقات والأقساط (${charges.length})', 'Charges & Installments (${charges.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          for (final c in charges)
                            Card(
                              child: ListTile(
                                leading: const Icon(Icons.receipt_long_outlined),
                                title: Text('${c.amount.toStringAsFixed(0)} — ${c.notes ?? s.t("رسوم دراسية", "Tuition")}'),
                                subtitle: Text('${s.t("الاستحقاق", "Due")}: ${c.dueDateIso ?? "—"}'),
                              ),
                            ),
                          const Divider(height: 24),
                          Text(
                            s.t('سجل المدفوعات والسندات (${payments.length})', 'Payments & Receipts (${payments.length})'),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          for (final p in payments)
                            Card(
                              child: ListTile(
                                leading: Icon(
                                  p.paymentStatus == 'verified'
                                      ? Icons.verified_outlined
                                      : (p.paymentStatus == 'reversed' ? Icons.undo : Icons.hourglass_bottom),
                                ),
                                title: Text('${p.amount.toStringAsFixed(0)} ${p.currencyCode} (${p.paymentMethod})'),
                                subtitle: Text(
                                  '${p.paymentStatus}${p.receiptNumber != null ? " • ${s.t("سند", "Receipt")} #${p.receiptNumber}" : ""}',
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  );
                },
              );
            },
          ),

          // Tab 5: Student Notes
          StreamBuilder<List<StudentNoteEntity>>(
            stream: pilotRepo.watchStudentNotes(widget.institutionId, studentId: st.id),
            builder: (context, noteSnap) {
              final notes = noteSnap.data ?? const <StudentNoteEntity>[];
              if (notes.isEmpty) {
                return Center(child: Text(s.t('لا توجد ملاحظات مسجلة لهذا الطالب.', 'No notes recorded yet.')));
              }
              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: notes.length,
                itemBuilder: (context, i) {
                  final n = notes[i];
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const Icon(Icons.sticky_note_2_outlined),
                      title: Text(n.title),
                      subtitle: Text('${n.body}\n[${n.noteType} • ${n.privacyLevel}]'),
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 150, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Text(v)),
        ],
      ),
    );
  }

  Widget _metric(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
        Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
      ],
    );
  }
}
