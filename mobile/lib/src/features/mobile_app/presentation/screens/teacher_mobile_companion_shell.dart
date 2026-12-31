import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_platform.dart';
import '../../../../core/l10n/app_preferences_providers.dart';
import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/widgets/seas_brand_logo.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/database_providers.dart';
import '../../../../database/repository_providers.dart';
import '../../../../sync/presentation/sync_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../../academic/domain/repositories/institutional_repository.dart';
import '../../../auth/domain/entities/auth_session.dart';
import '../../../exams/domain/entities/exam_entity.dart';
import '../../../exams/domain/repositories/exam_repository.dart';
import '../../../exams/presentation/screens/exams_screen.dart';
import '../../../omr_grading/presentation/screens/grading_hub_screen.dart';
import '../../../omr_grading/presentation/screens/live_camera_omr_scanner_screen.dart';
import '../../../pilot_ops/domain/entities/pilot_entities.dart';
import '../../../pilot_ops/domain/repositories/pilot_operations_repository.dart';
import '../../../pilot_ops/presentation/screens/attendance_screen.dart';
import '../../../pilot_ops/presentation/screens/homework_screen.dart';
import '../../../pilot_ops/presentation/screens/notes_and_notifications_screen.dart';
import '../../../pilot_ops/presentation/screens/timetable_screen.dart';
import '../../../reports/presentation/screens/gradebook_screen.dart';
import '../../../sheet_generator/domain/entities/omr_sheet_spec.dart';
import '../../../stage2_integration/domain/repositories/stage2_integration_repository.dart';

/// Independent **Teacher Android Mobile Companion** for Classroom Use.
///
/// Designed around a real teacher's mobile workflow inside the classroom:
/// 1. My Day (`يومي`) — Today's lessons timeline + 1-tap Camera OMR Scanner launch.
/// 2. Camera OMR (`التصحيح`) — Offline instant smartphone bubble-sheet scanning.
/// 3. Classroom (`الفصل`) — Fast mobile Attendance & Homework switcher.
/// 4. Exams & Bank (`الاختبارات`) — Strictly scoped to the teacher's assigned subjects.
/// 5. Timetable (`جدولي`) — Clean mobile weekly schedule.
class TeacherMobileCompanionShell extends ConsumerStatefulWidget {
  final AuthSession session;
  final InstitutionEntity? institution;

  const TeacherMobileCompanionShell({
    super.key,
    required this.session,
    required this.institution,
  });

  @override
  ConsumerState<TeacherMobileCompanionShell> createState() => _TeacherMobileCompanionShellState();
}

class _TeacherMobileCompanionShellState extends ConsumerState<TeacherMobileCompanionShell> {
  int _tabIndex = 0; // 0: My Day, 1: Camera OMR, 2: Classroom, 3: Exams+Bank, 4: Timetable
  int _classroomSegment = 0; // 0: Attendance, 1: Homework

  Future<void> _openTeacherProfileSheet(int pendingSync) async {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final session = widget.session;
    final instName = widget.institution?.name ?? session.institutionName;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: tokens.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: tokens.tealAccent,
                    foregroundColor: tokens.primaryNavy,
                    child: const Icon(Icons.cast_for_education_rounded, size: 26),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          session.fullName,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          '$instName (${widget.institution?.code ?? session.institutionCode}) • ${s.isArabic ? session.appRole.labelAr : session.appRole.labelEn}',
                          style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  SeasStatusPill(
                    label: session.hasCloudToken ? s.t('متصل', 'Online') : s.t('محلي', 'Offline'),
                    color: session.hasCloudToken ? tokens.success : tokens.warning,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (session.memberships.length > 1) ...[
                for (final m in session.memberships)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      m.institutionId == session.institutionId
                          ? Icons.check_circle_rounded
                          : Icons.school_outlined,
                      color: m.institutionId == session.institutionId
                          ? tokens.tealAccent
                          : tokens.textSecondary,
                    ),
                    title: Text(m.institutionName, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text('${s.t("رمز المدرسة", "Code")}: ${m.institutionCode}'),
                    onTap: m.institutionId == session.institutionId
                        ? null
                        : () async {
                            Navigator.of(ctx).pop();
                            await ref
                                .read(authSessionProvider.notifier)
                                .switchActiveInstitution(m.institutionId);
                          },
                  ),
                const Divider(height: 12),
              ],
              ListTile(
                leading: Icon(session.hasCloudToken ? Icons.cloud_sync_outlined : Icons.sync_outlined),
                title: Text(s.t('مزامنة الدرجات والحضور الآن', 'Sync Grades & Attendance')),
                trailing: pendingSync > 0
                    ? SeasStatusPill(label: '$pendingSync', color: tokens.warning)
                    : Icon(Icons.check_circle_outline, color: tokens.success, size: 20),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final report = await ref.read(syncControllerProvider.notifier).runSyncNow();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(report.summaryAr)));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.translate_rounded),
                title: Text(s.switchLanguage),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(appLocaleProvider.notifier).toggleLocale());
                },
              ),
              ListTile(
                leading: const Icon(Icons.brightness_6_outlined),
                title: Text(s.toggleTheme),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(appThemeModeProvider.notifier).toggleThemeMode());
                },
              ),
              const Divider(height: 16),
              ListTile(
                leading: Icon(Icons.logout_rounded, color: tokens.danger),
                title: Text(s.signOut, style: TextStyle(color: tokens.danger, fontWeight: FontWeight.w700)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(ref.read(authSessionProvider.notifier).signOutCompletely());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final session = widget.session;
    final inst = widget.institution;
    final instName = inst?.name ?? session.institutionName;
    final logoBytes = inst?.logoBytes;
    final p = session.permissions;

    final instRepo = ref.watch(institutionalRepositoryProvider);
    final s2Repo = ref.watch(stage2IntegrationRepositoryProvider);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final examRepo = ref.watch(examRepositoryProvider);
    final pendingSync =
        ref.watch(pendingSyncCountForInstitutionProvider(session.institutionId)).valueOrNull ?? 0;

    final now = DateTime.now();
    final seasDayOfWeek = now.weekday == DateTime.saturday
        ? 0
        : (now.weekday == DateTime.sunday ? 1 : now.weekday + 1);

    final dockItems = <SeasMobileDockItem>[
      SeasMobileDockItem(
        keyId: 'today',
        label: s.t('يومي', 'My Day'),
        icon: Icons.wb_sunny_outlined,
        selectedIcon: Icons.wb_sunny_rounded,
      ),
      SeasMobileDockItem(
        keyId: 'scan',
        label: s.t('التصحيح', 'Scan'),
        icon: Icons.document_scanner_outlined,
        selectedIcon: Icons.document_scanner_rounded,
      ),
      SeasMobileDockItem(
        keyId: 'classroom',
        label: s.t('الفصل', 'Class'),
        icon: Icons.fact_check_outlined,
        selectedIcon: Icons.fact_check_rounded,
      ),
      SeasMobileDockItem(
        keyId: 'exams',
        label: s.t('الاختبارات', 'Exams'),
        icon: Icons.assignment_outlined,
        selectedIcon: Icons.assignment_rounded,
      ),
      SeasMobileDockItem(
        keyId: 'timetable',
        label: s.t('جدولي', 'Schedule'),
        icon: Icons.calendar_view_week_outlined,
        selectedIcon: Icons.calendar_view_week_rounded,
      ),
    ];

    return Scaffold(
      backgroundColor: tokens.pageBackground,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Sleek Native Mobile Teacher Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Row(
                children: [
                  if (logoBytes != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: Image.memory(logoBytes, width: 38, height: 38, fit: BoxFit.contain),
                    )
                  else
                    const SeasBrandMark(size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          instName,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          s.t('رفيق المعلم الذكي', 'Teacher Classroom Companion'),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.tealAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  StreamBuilder<int>(
                    stream: pilotRepo.watchUnreadNotificationsCount(session.institutionId, session.userId),
                    builder: (context, unreadSnap) {
                      final unread = unreadSnap.data ?? 0;
                      return IconButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => Scaffold(
                              appBar: AppBar(title: Text(s.t('الإشعارات', 'Notifications'))),
                              body: NotesAndNotificationsScreen(
                                institutionId: session.institutionId,
                                currentUserId: session.userId,
                                filterTeacherId: session.userId,
                                canManageNotes: p.manageNotes,
                                canViewSensitiveNotes: p.viewSensitiveNotes,
                              ),
                            ),
                          ),
                        ),
                        icon: Badge(
                          isLabelVisible: unread > 0,
                          label: Text('$unread'),
                          child: Icon(Icons.notifications_none_rounded, color: tokens.textPrimary),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: () => unawaited(_openTeacherProfileSheet(pendingSync)),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: tokens.tealAccent, width: 1.8),
                      ),
                      child: CircleAvatar(
                        radius: 17,
                        backgroundColor: tokens.primaryNavy,
                        foregroundColor: Colors.white,
                        child: Text(
                          session.fullName.isNotEmpty ? session.fullName.characters.first : 'أ',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: switch (_tabIndex) {
                0 => _buildTeacherDayTab(
                    s,
                    tokens,
                    seasDayOfWeek: seasDayOfWeek,
                    instRepo: instRepo,
                    s2Repo: s2Repo,
                    pilotRepo: pilotRepo,
                    examRepo: examRepo,
                  ),
                1 => GradingHubScreen(
                    institutionId: session.institutionId,
                    institutionName: instName,
                    userId: session.userId,
                    filterTeacherId: session.userId,
                    canManualOverride: p.omrReview,
                    canApproveResults: p.resultsApprove,
                    canPublishResults: p.resultsPublish,
                  ),
                2 => Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                        child: SegmentedButton<int>(
                          segments: [
                            ButtonSegment<int>(
                              value: 0,
                              icon: const Icon(Icons.fact_check_outlined, size: 17),
                              label: Text(s.t('الحضور والغياب', 'Attendance')),
                            ),
                            ButtonSegment<int>(
                              value: 1,
                              icon: const Icon(Icons.menu_book_outlined, size: 17),
                              label: Text(s.t('الواجبات', 'Homework')),
                            ),
                            ButtonSegment<int>(
                              value: 2,
                              icon: const Icon(Icons.grading_outlined, size: 17),
                              label: Text(s.t('الدرجات', 'Grades')),
                            ),
                          ],
                          selected: <int>{_classroomSegment},
                          onSelectionChanged: (sel) => setState(() => _classroomSegment = sel.first),
                        ),
                      ),
                      Expanded(
                        child: _classroomSegment == 0
                            ? AttendanceScreen(
                                institutionId: session.institutionId,
                                currentUserId: session.userId,
                                canApprove: p.approveAttendance,
                                filterTeacherId: session.userId,
                              )
                            : _classroomSegment == 1
                                ? HomeworkScreen(
                                    institutionId: session.institutionId,
                                    currentUserId: session.userId,
                                    canManage: p.manageHomework,
                                    canGrade: p.gradeHomework || p.approveHomework,
                                    isOversightOnly: false,
                                  )
                                : GradebookScreen(
                                    institutionId: session.institutionId,
                                    currentUserId: session.userId,
                                    filterTeacherId: session.userId,
                                  ),
                      ),
                    ],
                  ),
                3 => ExamsScreen(
                    institutionId: session.institutionId,
                    institutionName: instName,
                    institutionLogoBytes: logoBytes,
                    userId: session.userId,
                    canManageAllExams: false,
                    includeQuestionBankTab: p.manageQuestionBank,
                    canViewAllQuestionBanks: false,
                  ),
                _ => TimetableScreen(
                    institutionId: session.institutionId,
                    canManage: false,
                    filterTeacherId: session.userId,
                  ),
              },
            ),
          ],
        ),
      ),
      bottomNavigationBar: SeasFloatingMobileDock(
        items: dockItems,
        selectedIndex: _tabIndex,
        onSelect: (i) => setState(() => _tabIndex = i),
      ),
    );
  }

  Widget _buildTeacherDayTab(
    SeasStrings s,
    SeasTokens tokens, {
    required int seasDayOfWeek,
    required InstitutionalRepository instRepo,
    required Stage2IntegrationRepository s2Repo,
    required PilotOperationsRepository pilotRepo,
    required ExamRepository examRepo,
  }) {
    final session = widget.session;
    return StreamBuilder<List<TeacherProfileEntity>>(
      stream: s2Repo.watchTeacherProfiles(session.institutionId),
      builder: (context, profSnap) {
        final profiles = profSnap.data ?? const <TeacherProfileEntity>[];
        final myIds = <String>{session.userId};
        for (final tp in profiles) {
          if (tp.userId == session.userId || tp.id == session.userId) {
            myIds.add(tp.id);
            if (tp.userId != null) myIds.add(tp.userId!);
          }
        }
        return StreamBuilder<List<TimetableSlotEntity>>(
          stream: pilotRepo.watchTimetable(session.institutionId, teacherIds: myIds),
          builder: (context, slotSnap) {
            final allSlots = slotSnap.data ?? const <TimetableSlotEntity>[];
            final todaySlots = allSlots.where((sl) => sl.dayOfWeek == seasDayOfWeek).toList();
            return StreamBuilder<List<SubjectEntity>>(
              stream: instRepo.watchSubjects(session.institutionId),
              builder: (context, subSnap) {
                final subMap = {for (final sb in (subSnap.data ?? const <SubjectEntity>[])) sb.id: sb.name};
                return StreamBuilder<List<AcademicUnitEntity>>(
                  stream: instRepo.watchAcademicUnits(session.institutionId),
                  builder: (context, unitSnap) {
                    final unitMap = {for (final u in (unitSnap.data ?? const <AcademicUnitEntity>[])) u.id: u.name};
                    return StreamBuilder<List<ExamEntity>>(
                      stream: examRepo.watchExams(session.institutionId),
                      builder: (context, examSnap) {
                        final myExams = (examSnap.data ?? const <ExamEntity>[])
                            .where((e) => e.createdBy == session.userId)
                            .toList();

                        return ListView(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                          children: [
                            SeasHeroBanner(
                              leading: Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: Colors.white.withAlpha(26),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: const Icon(Icons.wb_sunny_rounded, color: SeasTheme.goldAccent, size: 26),
                              ),
                              title: s.t('أهلاً بك، أ. ${session.fullName}', 'Hello, ${session.fullName}'),
                              subtitle: s.t(
                                'لديك ${todaySlots.length} حصص اليوم في جدولك الدراسي',
                                'You have ${todaySlots.length} lesson(s) scheduled today',
                              ),
                              bottomContent: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: tokens.tealAccent,
                                  foregroundColor: tokens.primaryNavy,
                                ),
                                onPressed: () async {
                                  if (myExams.isNotEmpty && AppPlatform.supportsLiveCameraScanner) {
                                    final targetExam = myExams.first;
                                    final versionKeys = <String, List<SheetQuestionSpec>>{
                                      for (final e in targetExam.answerKeysByVersion.entries)
                                        e.key.trim().toUpperCase(): e.value,
                                    };
                                    final locked = await s2Repo
                                        .watchExamVersionSnapshots(session.institutionId, examId: targetExam.id)
                                        .first;
                                    for (final snap in locked) {
                                      final specs = snap.toSheetQuestionSpecs();
                                      if (specs.isNotEmpty) {
                                        versionKeys[snap.versionCode.trim().toUpperCase()] = specs;
                                      }
                                    }
                                    if (!context.mounted) return;
                                    await Navigator.of(context).push<int>(
                                      MaterialPageRoute<int>(
                                        builder: (_) => LiveCameraOmrScannerScreen(
                                          institutionId: session.institutionId,
                                          userId: session.userId,
                                          exam: targetExam,
                                          versionKeys: versionKeys,
                                        ),
                                      ),
                                    );
                                    return;
                                  }
                                  setState(() => _tabIndex = 1);
                                },
                                icon: const Icon(Icons.camera_alt_rounded),
                                label: Text(
                                  s.t('بدء التصحيح الفوري بالكاميرا (بدون إنترنت)', 'Launch Offline Camera Grading'),
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(
                                  child: SeasMetricTile(
                                    label: s.t('حصص اليوم', 'Today Classes'),
                                    value: '${todaySlots.length}',
                                    icon: Icons.schedule_rounded,
                                    accentColor: tokens.info,
                                    onTap: () => setState(() => _tabIndex = 4),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: SeasMetricTile(
                                    label: s.t('اختباراتي', 'My Exams'),
                                    value: '${myExams.length}',
                                    icon: Icons.assignment_outlined,
                                    accentColor: tokens.tealAccent,
                                    onTap: () => setState(() => _tabIndex = 3),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            SeasSectionHeader(
                              title: s.t('جدول حصصك اليوم', 'Today\'s Lesson Timeline'),
                              trailing: TextButton(
                                onPressed: () => setState(() => _tabIndex = 4),
                                child: Text(s.t('الجدول الكامل', 'Full Week')),
                              ),
                            ),
                            const SizedBox(height: 8),
                            if (todaySlots.isEmpty)
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: Row(
                                    children: [
                                      Icon(Icons.event_available_rounded, color: tokens.tealAccent),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          s.t('لا توجد حصص مجدولة لك اليوم — يمكنك مراجعة الواجبات أو إعداد بنوك الأسئلة.',
                                              'No classes scheduled for you today.'),
                                          style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              for (final sl in todaySlots)
                                Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: tokens.primaryNavy,
                                      foregroundColor: Colors.white,
                                      child: Text('${sl.periodNumber}', style: const TextStyle(fontWeight: FontWeight.w800)),
                                    ),
                                    title: Text(
                                      subMap[sl.subjectId] ?? sl.subjectId,
                                      style: const TextStyle(fontWeight: FontWeight.w800),
                                    ),
                                    subtitle: Text(
                                      '${unitMap[sl.academicUnitId] ?? sl.academicUnitId} • ${sl.startTime} - ${sl.endTime}',
                                      style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: () => setState(() {
                                        _classroomSegment = 0;
                                        _tabIndex = 2;
                                      }),
                                      child: Text(s.t('تحضير', 'Roll Call'), style: const TextStyle(fontSize: 12)),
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
            );
          },
        );
      },
    );
  }
}
