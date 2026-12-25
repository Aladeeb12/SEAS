import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../domain/entities/student_guardian_portal_models.dart';

/// Unified, Authenticated, Mobile-First **Student & Guardian** Experience.
///
/// - Shared design system with role-aware permissions (`student` vs `guardian`).
/// - Guardians linked to multiple students can switch cleanly between them.
/// - Displays ONLY permitted academic profile, exam schedules, published & approved
///   official results, and authorized institutional announcements.
class StudentGuardianPortalScreen extends ConsumerStatefulWidget {
  final AuthSession session;

  const StudentGuardianPortalScreen({super.key, required this.session});

  @override
  ConsumerState<StudentGuardianPortalScreen> createState() => _StudentGuardianPortalScreenState();
}

class _StudentGuardianPortalScreenState extends ConsumerState<StudentGuardianPortalScreen> {
  int _tabIndex = 0; // 0: Results, 1: Schedule, 2: Announcements, 3: Profile
  bool _loading = true;
  String? _errorMsg;
  String? _selectedStudentId;
  StudentGuardianPortalSnapshot? _snapshot;

  @override
  void initState() {
    super.initState();
    unawaited(_loadData());
  }

  Future<void> _loadData({String? switchStudentId}) async {
    setState(() {
      _loading = true;
      _errorMsg = null;
    });
    try {
      final snap = await ref.read(studentGuardianPortalServiceProvider).loadPortalSnapshot(
            session: widget.session,
            selectedStudentId: switchStudentId ?? _selectedStudentId,
          );
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _selectedStudentId = snap.selectedStudentId;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final snap = _snapshot;
    final activeStudent = snap?.selectedStudent;

    return Scaffold(
      appBar: AppBar(
        title: SeasBrandLockup(
          variant: SeasLogoVariant.onDark,
          compact: true,
          isArabic: s.isArabic,
        ),
        actions: [
          IconButton(
            tooltip: s.switchLanguage,
            icon: const Icon(Icons.translate),
            onPressed: () => unawaited(ref.read(appLocaleProvider.notifier).toggleLocale()),
          ),
          IconButton(
            tooltip: s.toggleTheme,
            icon: const Icon(Icons.brightness_6_outlined),
            onPressed: () => unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode()),
          ),
          IconButton(
            tooltip: s.t('تحديث', 'Refresh'),
            onPressed: _loading ? null : () => unawaited(_loadData()),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: s.signOut,
            onPressed: () => unawaited(ref.read(authSessionProvider.notifier).signOutCompletely()),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: _loading && snap == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => _loadData(),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildHeaderBanner(s, tokens, snap, activeStudent),
                  if (snap != null && snap.isGuardianView && snap.linkedStudents.length > 1) ...[
                    const SizedBox(height: 12),
                    _buildStudentSwitcher(s, snap),
                  ],
                  if (_errorMsg != null) ...[
                    const SizedBox(height: 12),
                    Card(
                      color: tokens.danger.withAlpha(24),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _errorMsg!,
                          style: TextStyle(color: tokens.danger, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (_tabIndex == 0) _buildResultsTab(s, tokens, snap, activeStudent),
                  if (_tabIndex == 1) _buildScheduleTab(s, tokens, snap, activeStudent),
                  if (_tabIndex == 2) _buildFollowUpTab(s, tokens, activeStudent),
                  if (_tabIndex == 3) _buildAnnouncementsTab(s, tokens, snap),
                  if (_tabIndex == 4) _buildProfileTab(s, tokens, snap, activeStudent),
                ],
              ),
            ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.workspace_premium_outlined),
            selectedIcon: const Icon(Icons.workspace_premium),
            label: s.tabPublishedResults,
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_month_outlined),
            selectedIcon: const Icon(Icons.calendar_month),
            label: s.tabSchedules,
          ),
          NavigationDestination(
            icon: const Icon(Icons.fact_check_outlined),
            selectedIcon: const Icon(Icons.fact_check),
            label: s.t('الحضور والواجبات', 'Follow-Up'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.campaign_outlined),
            selectedIcon: const Icon(Icons.campaign),
            label: s.tabAnnouncements,
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline),
            selectedIcon: const Icon(Icons.person),
            label: s.tabProfile,
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderBanner(
    SeasStrings s,
    SeasTokens tokens,
    StudentGuardianPortalSnapshot? snap,
    PortalStudentProfile? student,
  ) {
    final logoBytes = snap?.logoBytes;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: tokens.heroGradient,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Wrap(
        alignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 12,
        children: [
          if (logoBytes != null)
            Container(
              width: 54,
              height: 54,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(logoBytes, fit: BoxFit.contain),
              ),
            )
          else
            const SeasBrandMark(size: 54, variant: SeasLogoVariant.onDark),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  snap?.institutionName ?? widget.session.institutionName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                ),
                const SizedBox(height: 3),
                Text(
                  student?.fullName ?? widget.session.fullName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  student != null
                      ? '${s.t("الرقم الأكاديمي", "Academic ID")}: ${student.academicNumber}'
                          '${student.seatingNumber != null ? " • ${s.t("رقم الجلوس", "Seat")}: ${student.seatingNumber}" : ""}'
                          '${student.classSection != null ? " • ${student.classSection}" : ""}'
                      : (s.isArabic ? widget.session.appRole.labelAr : widget.session.appRole.labelEn),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: SeasTheme.tealSecondary.withAlpha(45),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: SeasTheme.tealSecondary.withAlpha(190)),
            ),
            child: Text(
              s.readOnlyBadge,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStudentSwitcher(SeasStrings s, StudentGuardianPortalSnapshot snap) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.switchStudent,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final st in snap.linkedStudents)
                  ChoiceChip(
                    avatar: const Icon(Icons.school_outlined, size: 16),
                    label: Text('${st.fullName} (${st.academicNumber})'),
                    selected: st.studentId == _selectedStudentId,
                    onSelected: (_) => unawaited(_loadData(switchStudentId: st.studentId)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultsTab(
    SeasStrings s,
    SeasTokens tokens,
    StudentGuardianPortalSnapshot? snap,
    PortalStudentProfile? student,
  ) {
    if (student != null && !student.canViewResults) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(s.t(
            'صلاحية عرض النتائج غير مفعلة لهذا الارتباط من إدارة المؤسسة.',
            'Result visibility is not enabled for this guardian link.',
          )),
        ),
      );
    }

    final results = snap?.publishedResults ?? const <PortalPublishedResult>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _kpiTile(
              title: s.t('الاختبارات المنشورة', 'Published Exams'),
              value: '${results.length}',
              color: tokens.primaryNavy,
              icon: Icons.assignment_turned_in_outlined,
            ),
            _kpiTile(
              title: s.t('المعدل العام', 'Overall Average'),
              value: '${snap?.averagePercent ?? 0.0}%',
              color: tokens.tealAccent,
              icon: Icons.analytics_outlined,
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (results.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(s.noPublishedResults)),
            ),
          )
        else
          for (final r in results)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r.examTitle,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${r.subjectName} • ${r.examDateIso}',
                                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              '${r.officialScore} / ${r.officialTotalMarks}',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: r.isPassed ? tokens.success : tokens.danger,
                              ),
                            ),
                            Text(
                              '${r.officialPercentage}% (${r.gradeLabel(isArabic: s.isArabic)})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: r.isPassed ? tokens.success : tokens.danger,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: LinearProgressIndicator(
                        minHeight: 7,
                        value: (r.officialPercentage / 100.0).clamp(0.0, 1.0),
                        color: r.isPassed ? tokens.success : tokens.danger,
                        backgroundColor: tokens.subtleSurface,
                      ),
                    ),
                    if (r.approvedAttemptsCount > 1) ...[
                      const SizedBox(height: 6),
                      Text(
                        s.t(
                          'المحاولات المعتمدة: ${r.approvedAttemptsCount} • السياسة: ${r.scoringPolicyUsed}',
                          'Approved attempts: ${r.approvedAttemptsCount} • Policy: ${r.scoringPolicyUsed}',
                        ),
                        style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildScheduleTab(
    SeasStrings s,
    SeasTokens tokens,
    StudentGuardianPortalSnapshot? snap,
    PortalStudentProfile? student,
  ) {
    final schedules = snap?.schedules ?? const <PortalExamSchedule>[];
    if (schedules.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Text(s.t('لا توجد جداول اختبارات مسجلة حالياً.', 'No exam schedules assigned yet.')),
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final item in schedules)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: tokens.subtleSurface,
                foregroundColor: tokens.primaryNavy,
                child: const Icon(Icons.event_note_outlined),
              ),
              title: Text(item.examTitle, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(
                '${item.subjectName} • ${item.examDateIso} • ${item.durationMinutes} ${s.t("دقيقة", "min")}',
              ),
              trailing: Chip(label: Text('#${item.attemptNumber}')),
            ),
          ),
      ],
    );
  }

  Widget _buildFollowUpTab(
    SeasStrings s,
    SeasTokens tokens,
    PortalStudentProfile? student,
  ) {
    if (student == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(child: Text(s.t('لا يوجد طالب مرتبط بهذا الحساب بعد.', 'No linked student found.'))),
        ),
      );
    }
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final isStudentRole = widget.session.appRole.wireValue == 'student';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Approved Attendance
        StreamBuilder<List<AttendanceEntryEntity>>(
          stream: pilotRepo.watchStudentApprovedAttendance(widget.session.institutionId, student.studentId),
          builder: (context, attSnap) {
            final rows = attSnap.data ?? const <AttendanceEntryEntity>[];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('سجل الحضور المعتمد (${rows.length})', 'Approved Attendance (${rows.length})'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    if (rows.isEmpty)
                      Text(s.t('لا توجد سجلات حضور معتمدة بعد.', 'No approved attendance records yet.'),
                          style: TextStyle(color: tokens.textSecondary))
                    else
                      for (final r in rows.take(10))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text('${r.attendanceDateIso} (${r.attendanceMode})'),
                          trailing: Chip(label: Text(r.status)),
                        ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        // 2. Homework Submissions (Never shows unapproved scores)
        StreamBuilder<List<HomeworkSubmissionEntity>>(
          stream: pilotRepo.watchStudentHomeworkSubmissions(widget.session.institutionId, student.studentId),
          builder: (context, hwSnap) {
            final subs = hwSnap.data ?? const <HomeworkSubmissionEntity>[];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('الواجبات والتمارين (${subs.length})', 'Homework & Exercises (${subs.length})'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    if (subs.isEmpty)
                      Text(s.t('لا توجد واجبات مسجلة حالياً.', 'No homework submissions yet.'),
                          style: TextStyle(color: tokens.textSecondary))
                    else
                      for (final sb in subs)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text('${s.t("حالة التسليم", "Completion")}: ${sb.completionStatus}'),
                          subtitle: Text(
                            sb.isGradeApproved && sb.awardedScore != null
                                ? '${s.t("الدرجة المعتمدة", "Approved Score")}: ${sb.awardedScore}'
                                : s.t('قيد المراجعة والتقييم', 'Pending grading/approval'),
                          ),
                        ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        // 3. Permitted Notes (admin_only & staff_only strictly hidden!)
        StreamBuilder<List<StudentNoteEntity>>(
          stream: pilotRepo.watchStudentNotes(
            widget.session.institutionId,
            studentId: student.studentId,
            guardianOrStudentOnly: true,
            isStudentRole: isStudentRole,
          ),
          builder: (context, notesSnap) {
            final notes = notesSnap.data ?? const <StudentNoteEntity>[];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('الملاحظات التربوية المصرّح بها (${notes.length})', 'Permitted Notes (${notes.length})'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    if (notes.isEmpty)
                      Text(s.t('لا توجد ملاحظات منشورة حالياً.', 'No published notes yet.'),
                          style: TextStyle(color: tokens.textSecondary))
                    else
                      for (final nt in notes)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(nt.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(nt.body),
                        ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        // 4. User Notifications Inbox
        StreamBuilder<List<AppNotificationEntity>>(
          stream: pilotRepo.watchNotifications(widget.session.institutionId, widget.session.userId),
          builder: (context, nSnap) {
            final notifs = nSnap.data ?? const <AppNotificationEntity>[];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('الإشعارات والتنبيهات (${notifs.length})', 'Notifications (${notifs.length})'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    if (notifs.isEmpty)
                      Text(s.t('لا توجد تنبيهات جديدة.', 'No notifications yet.'),
                          style: TextStyle(color: tokens.textSecondary))
                    else
                      for (final n in notifs.take(10))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(n.body),
                          trailing: n.isRead
                              ? null
                              : TextButton(
                                  onPressed: () => unawaited(pilotRepo.markNotificationRead(n.id)),
                                  child: Text(s.t('مقروء', 'Read')),
                                ),
                        ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildAnnouncementsTab(
    SeasStrings s,
    SeasTokens tokens,
    StudentGuardianPortalSnapshot? snap,
  ) {
    final list = snap?.announcements ?? const <PortalAnnouncement>[];
    if (list.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Text(s.t('لا توجد إعلانات منشورة حالياً.', 'No announcements posted yet.')),
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final ann in list)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.campaign_outlined, size: 18, color: tokens.tealAccent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          ann.title,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(ann.body),
                  const SizedBox(height: 6),
                  Text(
                    ann.publishedAtUtc.toIso8601String().substring(0, 10),
                    style: TextStyle(fontSize: 11, color: tokens.textSecondary),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildProfileTab(
    SeasStrings s,
    SeasTokens tokens,
    StudentGuardianPortalSnapshot? snap,
    PortalStudentProfile? student,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.tabProfile,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const Divider(height: 20),
            _profileRow(s.t('المؤسسة', 'Institution'), snap?.institutionName ?? widget.session.institutionName),
            _profileRow(
              s.t('صاحب الحساب', 'Account Holder'),
              '${widget.session.fullName} (${s.isArabic ? widget.session.appRole.labelAr : widget.session.appRole.labelEn})',
            ),
            if (student != null) ...[
              _profileRow(s.t('اسم الطالب', 'Student Name'), student.fullName),
              _profileRow(s.t('الرقم الأكاديمي', 'Academic Number'), student.academicNumber),
              if (student.seatingNumber != null)
                _profileRow(s.t('رقم الجلوس', 'Seating Number'), student.seatingNumber!),
              if (student.classSection != null)
                _profileRow(s.t('الصف / الفصل', 'Class / Section'), student.classSection!),
              _profileRow(s.t('حالة القيد', 'Enrollment Status'), student.enrollmentStatus),
            ],
            _profileRow(
              s.t('وضع الاتصال', 'Connection'),
              (snap?.isFromCloud ?? false)
                  ? s.t('متصل بسحابة SEAS OMR', 'Connected to SEAS OMR Cloud')
                  : s.t('وضع الذاكرة المحلية المؤقتة', 'Local Cached Mode'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _profileRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  Widget _kpiTile({
    required String title,
    required String value,
    required Color color,
    required IconData icon,
  }) {
    return SizedBox(
      width: 210,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: color.withAlpha(30),
                foregroundColor: color,
                child: Icon(icon),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: color),
                    ),
                    Text(title, style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
