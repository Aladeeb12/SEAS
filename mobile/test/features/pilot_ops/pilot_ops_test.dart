import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/src/database/app_database.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_institutional_repository.dart';
import 'package:seas_mobile/src/features/academic/data/repositories/drift_student_repository.dart';
import 'package:seas_mobile/src/features/auth/domain/entities/rbac_permissions.dart';
import 'package:seas_mobile/src/features/pilot_ops/data/repositories/drift_pilot_operations_repository.dart';
import 'package:seas_mobile/src/features/stage2_integration/data/repositories/drift_stage2_integration_repository.dart';

void main() {
  late AppDatabase db;
  late DriftStudentRepository studentRepo;
  late DriftInstitutionalRepository instRepo;
  late DriftPilotOperationsRepository pilotRepo;

  setUp(() {
    db = AppDatabase.forTesting(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    studentRepo = DriftStudentRepository(db);
    instRepo = DriftInstitutionalRepository(db);
    pilotRepo = DriftPilotOperationsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Rapid School Pilot — Multi-Role RBAC & School Operations Tests', () {
    test('Multi-role RbacEvaluator enforces deny > allow and isolates Accountant from grades', () {
      final acctPerms = RbacEvaluator.computeEffectivePermissions(activeRoles: const ['accountant']);
      expect(acctPerms.contains('fees.manage'), isTrue);
      expect(acctPerms.contains('fees.payments.record'), isTrue);
      expect(acctPerms.contains('results.approve'), isFalse);
      expect(acctPerms.contains('results.access_policy.manage'), isFalse);

      final multiWithDeny = RbacEvaluator.computeEffectivePermissions(
        activeRoles: const ['teacher', 'omr_operator'],
        allowOverrides: const ['reports.export'],
        denyOverrides: const ['omr.scan'],
      );
      expect(multiWithDeny.contains('reports.export'), isTrue);
      expect(multiWithDeny.contains('omr.scan'), isFalse);
      expect(multiWithDeny.contains('homework.manage'), isTrue);
    });

    test('Institution fee activation holds new student until account setup and restores on disable', () async {
      var institution = await studentRepo.upsertInstitution(
        code: 'fee-gate-school',
        name: 'Fee Gate School',
      );
      final existingStudent = await studentRepo.upsertStudent(
        institutionId: institution.id,
        academicNumber: 'FEE-000',
        fullName: 'Existing Active Student',
      );
      expect(existingStudent.enrollmentStatus, 'active');

      institution = await studentRepo.upsertInstitution(
        id: institution.id,
        code: institution.code,
        name: institution.name,
        feesEnabled: true,
        feeAdmissionPolicy: 'require_fee_setup',
      );
      expect(institution.feesEnabled, isTrue);
      expect(institution.feeAdmissionPolicy, 'require_fee_setup');
      final afterEnable = await studentRepo.watchStudents(institution.id).first;
      expect(
        afterEnable.singleWhere((row) => row.id == existingStudent.id).enrollmentStatus,
        'pending_fee',
      );

      final student = await studentRepo.upsertStudent(
        institutionId: institution.id,
        academicNumber: 'FEE-001',
        fullName: 'Student Pending Fees',
      );
      expect(student.enrollmentStatus, 'pending_fee');

      await expectLater(
        studentRepo.setStudentEnrollmentStatus(
          studentId: student.id,
          enrollmentStatus: 'active',
        ),
        throwsStateError,
      );

      final year = await instRepo.upsertAcademicYear(
        institutionId: institution.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      await pilotRepo.upsertStudentFeeAccount(
        institutionId: institution.id,
        studentId: student.id,
        academicYearId: year.id,
        addChargeAmount: 25000,
        actorUserId: 'admin-fee',
      );

      await studentRepo.setStudentEnrollmentStatus(
        studentId: student.id,
        enrollmentStatus: 'active',
      );
      final activeStudents = await studentRepo.watchStudents(institution.id).first;
      expect(activeStudents.singleWhere((row) => row.id == student.id).enrollmentStatus, 'active');

      final secondStudent = await studentRepo.upsertStudent(
        institutionId: institution.id,
        academicNumber: 'FEE-002',
        fullName: 'Student Waiting for Fees',
      );
      expect(secondStudent.enrollmentStatus, 'pending_fee');

      institution = await studentRepo.upsertInstitution(
        id: institution.id,
        code: institution.code,
        name: institution.name,
        feesEnabled: false,
        feeAdmissionPolicy: 'allow',
      );
      expect(institution.feesEnabled, isFalse);
      final afterDisable = await studentRepo.watchStudents(institution.id).first;
      expect(
        afterDisable.singleWhere((row) => row.id == secondStudent.id).enrollmentStatus,
        'active',
      );
    });

    test('Disabled institution fees block new charges without deleting fee history', () async {
      final institution = await studentRepo.upsertInstitution(
        code: 'fees-disabled-school',
        name: 'Fees Disabled School',
      );
      expect(institution.feesEnabled, isFalse);
      final year = await instRepo.upsertAcademicYear(
        institutionId: institution.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final student = await studentRepo.upsertStudent(
        institutionId: institution.id,
        academicNumber: 'FEE-OFF-001',
        fullName: 'No New Charges Student',
      );

      await expectLater(
        pilotRepo.upsertStudentFeeAccount(
          institutionId: institution.id,
          studentId: student.id,
          academicYearId: year.id,
          addChargeAmount: 10000,
          actorUserId: 'fee-admin',
        ),
        throwsStateError,
      );
      expect(await db.select(db.studentFeeAccounts).get(), isEmpty);
      expect(
        (await db.select(db.syncOutboxEntries).get())
            .where((row) => row.entityType == 'student_fee_charges'),
        isEmpty,
      );
    });

    test('Unpaid fee policy blocks attendance until settlement or exemption', () async {
      final institution = await studentRepo.upsertInstitution(
        code: 'attendance-fee-school',
        name: 'Attendance Fee School',
        feesEnabled: true,
        feeAdmissionPolicy: 'block_unpaid_entry',
      );
      final year = await instRepo.upsertAcademicYear(
        institutionId: institution.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final student = await studentRepo.upsertStudent(
        institutionId: institution.id,
        academicUnitId: 'class-fee-gate',
        academicNumber: 'FEE-ATT-001',
        fullName: 'Student with outstanding fees',
      );
      final session = await pilotRepo.createOrOpenAttendanceSession(
        institutionId: institution.id,
        academicYearId: year.id,
        academicUnitId: 'class-fee-gate',
        attendanceMode: 'daily',
        attendanceDateIso: '2026-12-25',
        recordedBy: 'teacher-fee',
      );

      Future<void> record() => pilotRepo.recordAttendanceStatus(
            institutionId: institution.id,
            sessionId: session.id,
            attendanceMode: 'daily',
            studentId: student.id,
            academicUnitId: 'class-fee-gate',
            attendanceDateIso: '2026-12-25',
            status: 'present',
            recordedBy: 'teacher-fee',
          );

      await expectLater(record(), throwsStateError);

      await pilotRepo.upsertStudentFeeAccount(
        institutionId: institution.id,
        studentId: student.id,
        academicYearId: year.id,
        addChargeAmount: 10000,
        actorUserId: 'fee-admin',
      );
      await expectLater(record(), throwsStateError);

      await pilotRepo.upsertStudentFeeAccount(
        institutionId: institution.id,
        studentId: student.id,
        academicYearId: year.id,
        isExempted: true,
        exemptionReason: 'إعفاء معتمد',
        actorUserId: 'fee-admin',
      );
      await record();
      final entries = await db.select(db.attendanceEntries).get();
      expect(entries, hasLength(1));
      expect(entries.single.studentId, student.id);
    });

    test('Linked Accounts auto-matches existing guardian by normalized phone without duplicates', () async {
      final inst = await studentRepo.upsertInstitution(code: 'sch1', name: 'Pilot School');
      final s1 = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '2026001',
        fullName: 'Student One',
      );
      final s2 = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '2026002',
        fullName: 'Student Two',
      );

      final link1 = await pilotRepo.findOrCreateGuardianAndLink(
        institutionId: inst.id,
        studentId: s1.id,
        guardianFullName: 'Parent Ali',
        guardianPhone: '+967 777 123 456',
      );
      expect(link1.reused, isFalse);

      final link2 = await pilotRepo.findOrCreateGuardianAndLink(
        institutionId: inst.id,
        studentId: s2.id,
        guardianFullName: 'Parent Ali Duplicate',
        guardianPhone: '+967777123456',
      );
      expect(link2.reused, isTrue);
      expect(link2.guardianId, equals(link1.guardianId));
    });

    test('Timetable conflict guard, Attendance post-approval notification, and Homework NULL-before-grading', () async {
      final inst = await studentRepo.upsertInstitution(code: 'sch2', name: 'Pilot School 2');
      final year = await instRepo.upsertAcademicYear(
        institutionId: inst.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final c1 = await instRepo.upsertAcademicUnit(institutionId: inst.id, name: 'Grade 9A', unitLevel: 'class');
      final c2 = await instRepo.upsertAcademicUnit(institutionId: inst.id, name: 'Grade 9B', unitLevel: 'class');
      final subj = await instRepo.upsertSubject(institutionId: inst.id, code: 'MATH', name: 'Math');

      await pilotRepo.upsertTimetableSlot(
        institutionId: inst.id,
        academicYearId: year.id,
        academicUnitId: c1.id,
        subjectId: subj.id,
        teacherId: 'teacher-1',
        dayOfWeek: 0,
        periodNumber: 1,
        startTime: '08:00',
        endTime: '08:45',
      );

      // Same teacher in different class at same day/period MUST throw!
      await expectLater(
        () => pilotRepo.upsertTimetableSlot(
          institutionId: inst.id,
          academicYearId: year.id,
          academicUnitId: c2.id,
          subjectId: subj.id,
          teacherId: 'teacher-1',
          dayOfWeek: 0,
          periodNumber: 1,
          startTime: '08:00',
          endTime: '08:45',
        ),
        throwsStateError,
      );

      // Attendance: zero notifications before approval, deduplicated notifications after approval
      final stu = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicUnitId: c1.id,
        academicNumber: '1001',
        fullName: 'Ahmed',
      );
      final sess = await pilotRepo.createOrOpenAttendanceSession(
        institutionId: inst.id,
        academicYearId: year.id,
        academicUnitId: c1.id,
        attendanceMode: 'daily',
        attendanceDateIso: '2026-10-15',
        recordedBy: 'teacher-1',
      );
      await pilotRepo.recordAttendanceStatus(
        institutionId: inst.id,
        sessionId: sess.id,
        attendanceMode: 'daily',
        studentId: stu.id,
        academicUnitId: c1.id,
        attendanceDateIso: '2026-10-15',
        status: 'absent',
        recordedBy: 'teacher-1',
      );

      final beforeApprovalOutbox = await db.select(db.syncOutboxEntries).get();
      expect(
        beforeApprovalOutbox.any(
          (entry) => entry.entityType == 'attendance_sessions' && entry.entityId == sess.id,
        ),
        isTrue,
      );
      final dailyAttendanceOutbox = beforeApprovalOutbox.where(
        (entry) => entry.entityType == 'daily_attendance',
      );
      expect(dailyAttendanceOutbox, isNotEmpty);
      expect(dailyAttendanceOutbox.any((entry) => entry.payloadJson.contains('"status":"absent"')), isTrue);

      final beforeCount = await pilotRepo.watchNotifications(inst.id, 'teacher-1').first;
      expect(beforeCount, isEmpty);

      final sent = await pilotRepo.approveAttendanceSessionAndNotify(
        sessionId: sess.id,
        approvedBy: 'teacher-1',
      );
      expect(sent, equals(1));

      final afterApprovalOutbox = await db.select(db.syncOutboxEntries).get();
      final approvedAttendanceOutbox = afterApprovalOutbox.where(
        (entry) => entry.entityType == 'daily_attendance',
      );
      expect(
        approvedAttendanceOutbox.any(
          (entry) => entry.payloadJson.contains('"approval_status":"approved"'),
        ),
        isTrue,
      );
      expect(
        afterApprovalOutbox.any(
          (entry) => entry.entityType == 'notifications' &&
              entry.payloadJson.contains('attendance_absent_daily'),
        ),
        isTrue,
      );

      // Homework: NEVER auto-assign 0 before explicit grading
      final hw = await pilotRepo.createHomeworkAssignment(
        institutionId: inst.id,
        academicYearId: year.id,
        academicUnitId: c1.id,
        subjectId: subj.id,
        teacherId: 'teacher-1',
        title: 'Paper Exercise 1',
        homeworkType: 'paper',
        maxScore: 10.0,
      );
      final sub = await pilotRepo.submitHomework(
        institutionId: inst.id,
        homeworkId: hw.id,
        studentId: stu.id,
        completionStatus: 'completed_in_class',
      );
      expect(sub.awardedScore, isNull);
      expect(sub.gradingStatus, equals('pending_review'));
    });

    test('Tuition Fees Maker-Checker & Optional Result Access Hold Policy (Scenario 7 & 8)', () async {
      final inst = await studentRepo.upsertInstitution(
        code: 'sch3',
        name: 'Pilot School 3',
        feesEnabled: true,
      );
      final year = await instRepo.upsertAcademicYear(
        institutionId: inst.id,
        name: '2026-2027',
        startDateIso: '2026-09-01',
        endDateIso: '2027-06-30',
        isCurrent: true,
      );
      final stu = await studentRepo.upsertStudent(
        institutionId: inst.id,
        academicNumber: '3001',
        fullName: 'Sara',
      );

      final acct = await pilotRepo.upsertStudentFeeAccount(
        institutionId: inst.id,
        studentId: stu.id,
        academicYearId: year.id,
        addChargeAmount: 100000,
        addDiscountAmount: 10000,
        actorUserId: 'acct-1',
      );
      expect(acct.balanceDue, equals(90000));
      final individualCharges = await (db.select(db.studentFeeCharges)
            ..where((row) => row.institutionId.equals(inst.id) & row.studentId.equals(stu.id)))
          .get();
      expect(individualCharges, hasLength(1));
      expect(individualCharges.single.amount, equals(100000));
      expect(individualCharges.single.discountAmount, equals(10000));
      expect(individualCharges.single.categoryId, isNotNull);
      final individualChargeOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) =>
                row.entityType.equals('student_fee_charges') & row.entityId.equals(individualCharges.single.id)))
          .get();
      expect(individualChargeOutbox, hasLength(1));
      expect(individualChargeOutbox.single.payloadJson, contains('"gross_amount":100000'));
      expect(individualChargeOutbox.single.payloadJson, contains('"discount_amount":10000'));
      expect(
        await (db.select(db.syncOutboxEntries)
              ..where((row) => row.entityType.equals('student_fee_accounts') & row.entityId.equals(acct.id)))
            .get(),
        hasLength(1),
      );

      await pilotRepo.saveResultAccessPolicy(
        institutionId: inst.id,
        policyMode: 'custom_threshold',
        minArrearsAmount: 50000,
        bannerMessageAr: 'تنبيه',
        bannerMessageEn: 'Notice',
        isActive: true,
        actorUserId: 'admin-1',
      );
      expect(
        await pilotRepo.isStudentResultHeld(institutionId: inst.id, examId: 'ex-1', studentId: stu.id),
        isTrue,
      );

      final pay = await pilotRepo.recordTuitionPayment(
        institutionId: inst.id,
        accountId: acct.id,
        studentId: stu.id,
        amount: 50000,
        paymentMethod: 'cash',
        recordedBy: 'acct-1',
      );
      final paymentOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) => row.entityType.equals('student_fee_payments') & row.entityId.equals(pay.id)))
          .get();
      expect(paymentOutbox, hasLength(1));
      expect(paymentOutbox.single.payloadJson, contains('"payment_status":"submitted"'));
      expect(paymentOutbox.single.payloadJson, contains('"recorded_by":"acct-1"'));

      // Maker-Checker blocks self-verification by non-owner recorder
      await expectLater(
        () => pilotRepo.verifyTuitionPayment(
          paymentId: pay.id,
          verifierUserId: 'acct-1',
          isInstitutionOwner: false,
          approve: true,
        ),
        throwsStateError,
      );

      // Distinct approver verifies -> balance drops to 40,000 (< 50,000 threshold -> hold lifted!)
      final verified = await pilotRepo.verifyTuitionPayment(
        paymentId: pay.id,
        verifierUserId: 'admin-1',
        isInstitutionOwner: false,
        approve: true,
      );
      expect(verified.paymentStatus, equals('verified'));
      expect(verified.receiptNumber, startsWith('RCP-'));
      final approvalOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) =>
                row.entityType.equals('fee_payment_verifications') & row.entityId.equals(pay.id)))
          .get();
      expect(approvalOutbox, hasLength(1));
      expect(approvalOutbox.single.payloadJson, contains('"approve":true'));
      expect(approvalOutbox.single.payloadJson, contains('"requesting_user_id":"admin-1"'));
      expect(
        await pilotRepo.isStudentResultHeld(institutionId: inst.id, examId: 'ex-1', studentId: stu.id),
        isFalse,
      );

      // Reversal is a dedicated command; a verified payment is never REST-upserted.
      final stage2Repo = DriftStage2IntegrationRepository(db);
      await stage2Repo.reverseVerifiedTuitionPayment(
        institutionId: inst.id,
        paymentId: pay.id,
        actorUserId: 'admin-2',
        reason: 'تسوية محاسبية معتمدة',
      );
      final reversalOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) =>
                row.entityType.equals('fee_payment_reversals') & row.entityId.equals(pay.id)))
          .get();
      expect(reversalOutbox, hasLength(1));
      expect(reversalOutbox.single.payloadJson, contains('"requesting_user_id":"admin-2"'));
      expect(reversalOutbox.single.payloadJson, contains('"reason":"تسوية محاسبية معتمدة"'));
      final allPaymentOutbox = await (db.select(db.syncOutboxEntries)
            ..where((row) =>
                row.entityType.equals('student_fee_payments') &
                row.entityId.equals(pay.id)))
          .get();
      expect(
        allPaymentOutbox.any((row) => row.payloadJson.contains('"payment_status":"reversed"')),
        isFalse,
      );
    });
  });
}
