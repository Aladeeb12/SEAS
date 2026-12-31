import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/l10n/seas_strings.dart';
import '../../../../core/theme/seas_theme.dart';
import '../../../../core/utils/user_friendly_errors.dart';
import '../../../../core/widgets/seas_modern_ui.dart';
import '../../../../database/repository_providers.dart';
import '../../../academic/domain/entities/institutional_entities.dart';
import '../../../academic/domain/entities/student_entity.dart';
import '../../domain/entities/pilot_entities.dart';

/// Student Tuition Fees & Optional Result Access Policy Screen.
///
/// STRICT ARCHITECTURAL SEPARATION:
/// - Manages ONLY student tuition fees (Student/Guardian -> School).
/// - Completely independent from SEAS OMR Platform SaaS Subscription Billing!
/// - Accountant role can manage tuition & record/verify payments (Maker-Checker)
///   but CANNOT access exam grades or configure Result Hold Policies!
class TuitionFeesAndPolicyScreen extends ConsumerStatefulWidget {
  final String institutionId;
  final String currentUserId;
  final bool isInstitutionOwner;
  final bool canManageFees;
  final bool canRecordPayments;
  final bool canApprovePayments;
  final bool canManageResultPolicy;

  const TuitionFeesAndPolicyScreen({
    super.key,
    required this.institutionId,
    required this.currentUserId,
    required this.isInstitutionOwner,
    required this.canManageFees,
    required this.canRecordPayments,
    required this.canApprovePayments,
    required this.canManageResultPolicy,
  });

  @override
  ConsumerState<TuitionFeesAndPolicyScreen> createState() => _TuitionFeesAndPolicyScreenState();
}

class _TuitionFeesAndPolicyScreenState extends ConsumerState<TuitionFeesAndPolicyScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _policyThresholdCtrl = TextEditingController(text: '0');
  final TextEditingController _accountSearchCtrl = TextEditingController();
  String _accountQuery = '';
  String _feeStatusFilter = 'ALL'; // ALL | paid | due | exempted
  String _feeClassFilter = 'ALL';
  String _policyMode = 'unrestricted';
  bool _policyIsActive = false;
  bool _policyHydrated = false;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: widget.canManageResultPolicy ? 3 : 2, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _policyThresholdCtrl.dispose();
    _accountSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openBatchGenerateDialog({
    required List<AcademicYearEntity> years,
    required List<AcademicUnitEntity> units,
  }) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (years.isEmpty) return;
    final s2Repo = ref.read(stage2IntegrationRepositoryProvider);
    await s2Repo.seedDefaultFeeCategories(institutionId: widget.institutionId);
    final categories = await s2Repo.watchFeeCategories(widget.institutionId).first;
    if (!mounted || categories.isEmpty) return;

    var yearId = years.first.id;
    var catId = categories.first.id;
    var scope = 'institution';
    String? targetUnitId = units.isNotEmpty ? units.first.id : null;
    final amountCtrl = TextEditingController(text: categories.first.defaultAmount.toStringAsFixed(0));
    final batchTitleCtrl = TextEditingController(
      text: s.t(
        'دفعة ${categories.first.name} (${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')})',
        '${categories.first.name} (${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')})',
      ),
    );
    final dueCtrl = TextEditingController(
      text: DateTime.now().add(const Duration(days: 30)).toIso8601String().substring(0, 10),
    );
    final notesCtrl = TextEditingController(text: categories.first.name);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إصدار رسوم جماعية للطلاب', 'Generate Batch Tuition Fees')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: yearId,
                    decoration: InputDecoration(labelText: s.t('السنة الدراسية', 'Academic Year')),
                    items: [for (final y in years) DropdownMenuItem<String>(value: y.id, child: Text(y.name, maxLines: 1, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) {
                      if (v != null) setDlg(() => yearId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: catId,
                    decoration: InputDecoration(labelText: s.t('نوع الرسوم *', 'Fee Category *')),
                    items: [for (final c in categories) DropdownMenuItem<String>(value: c.id, child: Text('${c.name} (${c.defaultAmount.toStringAsFixed(0)} ${c.currencyCode})', maxLines: 1, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) {
                      if (v == null) return;
                      final chosen = categories.firstWhere((c) => c.id == v);
                      setDlg(() {
                        catId = v;
                        amountCtrl.text = chosen.defaultAmount.toStringAsFixed(0);
                        notesCtrl.text = chosen.name;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: scope,
                    decoration: InputDecoration(labelText: s.t('النطاق المستهدف', 'Target Scope')),
                    items: [
                      DropdownMenuItem<String>(value: 'institution', child: Text(s.t('جميع طلاب المؤسسة', 'All Institution Students'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem<String>(value: 'academic_unit', child: Text(s.t('صف / شعبة محددة', 'Specific Class / Section'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) setDlg(() => scope = v);
                    },
                  ),
                  if (scope == 'academic_unit' && units.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SeasSearchableSelect<String?>(
                      labelText: s.t('الصف / الشعبة (ابحث بالاسم)', 'Class / Section'),
                      value: targetUnitId,
                      options: [
                        for (final u in units)
                          SeasSelectOption<String?>(
                            value: u.id,
                            label: u.name,
                            subtitle: u.levelLabelAr,
                          ),
                      ],
                      onChanged: (v) => setDlg(() => targetUnitId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: s.t('المبلغ *', 'Amount *')),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: batchTitleCtrl,
                    decoration: InputDecoration(
                      labelText: s.t('اسم الدفعة المالية *', 'Fee Batch Title *'),
                      helperText: s.t(
                        'يمنع النظام تلقائياً تكرار إصدار نفس الدفعة لنفس الطالب.',
                        'Duplicate charges for the same student and batch are prevented automatically.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: dueCtrl,
                    readOnly: true,
                    decoration: InputDecoration(
                      labelText: s.t('تاريخ الاستحقاق', 'Due Date'),
                      suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
                    ),
                    onTap: () async {
                      final initial = DateTime.tryParse(dueCtrl.text) ?? DateTime.now().add(const Duration(days: 30));
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: initial,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2040),
                      );
                      if (picked != null) {
                        setDlg(() => dueCtrl.text = picked.toIso8601String().substring(0, 10));
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: notesCtrl,
                    decoration: InputDecoration(labelText: s.t('ملاحظات إضافية', 'Notes')),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                final amt = double.tryParse(amountCtrl.text.trim()) ?? 0.0;
                final cleanBatchTitle = batchTitleCtrl.text.trim();
                if (amt <= 0 || cleanBatchTitle.isEmpty) return;
                final autoBatchKey =
                    'BATCH_${yearId.substring(0, yearId.length >= 8 ? 8 : yearId.length)}_${catId.substring(0, catId.length >= 8 ? 8 : catId.length)}_${cleanBatchTitle.replaceAll(RegExp(r'\s+'), '_')}';
                final res = await s2Repo.generateBatchFeeCharges(
                  institutionId: widget.institutionId,
                  academicYearId: yearId,
                  categoryId: catId,
                  batchKey: autoBatchKey,
                  amount: amt,
                  targetScope: scope,
                  targetAcademicUnitId: scope == 'academic_unit' ? targetUnitId : null,
                  dueDateIso: dueCtrl.text.trim().isEmpty ? null : dueCtrl.text.trim(),
                  notes: notesCtrl.text.trim().isEmpty ? cleanBatchTitle : notesCtrl.text.trim(),
                  createdBy: widget.currentUserId,
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(s.t(
                      'تم إصدار ${res.createdCount} استحقاقاً جديداً وتخطي ${res.skippedCount} مكرراً بنجاح ✓',
                      'Generated ${res.createdCount} charge(s), skipped ${res.skippedCount} duplicate(s) ✓',
                    )),
                  ),
                );
              },
              child: Text(s.t('إصدار الاستحقاقات', 'Generate Charges')),
            ),
          ],
        ),
      ),
    );
    amountCtrl.dispose();
    batchTitleCtrl.dispose();
    dueCtrl.dispose();
    notesCtrl.dispose();
  }

  Future<void> _openReversePaymentDialog(StudentFeePaymentEntity payment) async {
    final s = SeasStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final reasonCtrl = TextEditingController();
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('عكس دفعة معتمدة بتدقيق (بدون حذف)', 'Audited Payment Reversal')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.t(
                    'سيتم عكس الدفعة (${payment.amount.toStringAsFixed(0)} ${payment.currencyCode}) وإعادة احتساب الرصيد المستحق وتسجيل السبب في سجل التدقيق الدائم.',
                    'Reverses payment (${payment.amount.toStringAsFixed(0)} ${payment.currencyCode}), recalculates balance, and appends an immutable audit log.',
                  ),
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  decoration: InputDecoration(labelText: s.t('سبب العكس الإلزامي *', 'Mandatory Reversal Reason *')),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(err!, style: const TextStyle(color: SeasTheme.dangerRed, fontSize: 12.5)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SeasTheme.dangerRed),
              onPressed: () async {
                try {
                  await ref.read(stage2IntegrationRepositoryProvider).reverseVerifiedTuitionPayment(
                        institutionId: widget.institutionId,
                        paymentId: payment.id,
                        actorUserId: widget.currentUserId,
                        reason: reasonCtrl.text.trim(),
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  messenger.showSnackBar(
                    SnackBar(content: Text(s.t('تم عكس الدفعة وتحديث الرصيد بتدقيق ✓', 'Payment reversed & audited ✓'))),
                  );
                } catch (e) {
                  setDlg(() => err = e.toString().replaceFirst('Invalid argument(s): ', '').replaceFirst('Bad state: ', ''));
                }
              },
              child: Text(s.t('تأكيد العكس', 'Confirm Reversal')),
            ),
          ],
        ),
      ),
    );
    reasonCtrl.dispose();
  }

  Future<void> _openAddChargeDialog({
    required List<StudentEntity> students,
    required List<AcademicYearEntity> years,
  }) async {
    final s = SeasStrings.of(context);
    if (students.isEmpty || years.isEmpty) return;
    var studentId = students.first.id;
    final chargeCtrl = TextEditingController(text: '50000');
    final discountCtrl = TextEditingController(text: '0');
    var currency = 'YER';
    var isExempt = false;
    final exemptReasonCtrl = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.t('إضافة رسوم دراسية / خصم / إعفاء لطالب', 'Add Tuition Charge / Discount / Exemption')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SeasSearchableSelect<String>(
                    labelText: s.t('الطالب * (ابحث بالاسم أو الرقم الأكاديمي أو الصف)', 'Student *'),
                    value: studentId,
                    prefixIcon: Icons.person_search_outlined,
                    options: [
                      for (final st in students)
                        SeasSelectOption<String>(
                          value: st.id,
                          label: '${st.fullName} (${st.academicNumber})',
                          subtitle: st.classSection,
                          searchKeywords: '${st.academicNumber} ${st.classSection ?? ""}',
                        ),
                    ],
                    onChanged: (v) => setDlg(() => studentId = v),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: chargeCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(labelText: s.t('مبلغ الرسوم', 'Fee Amount')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 110,
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          value: currency,
                          decoration: InputDecoration(labelText: s.t('العملة', 'Currency')),
                          items: const [
                            DropdownMenuItem<String>(value: 'YER', child: Text('YER', maxLines: 1, overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem<String>(value: 'SAR', child: Text('SAR', maxLines: 1, overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem<String>(value: 'USD', child: Text('USD', maxLines: 1, overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (v) {
                            if (v != null) setDlg(() => currency = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: discountCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: s.t('خصم / منحة (إن وجد)', 'Discount / Scholarship')),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.t('إعفاء كامل من الرسوم (يرفع أي حجب تلقائياً)', 'Full Tuition Exemption')),
                    value: isExempt,
                    onChanged: (v) => setDlg(() => isExempt = v),
                  ),
                  if (isExempt)
                    TextField(
                      controller: exemptReasonCtrl,
                      decoration: InputDecoration(labelText: s.t('سبب الإعفاء', 'Exemption Reason')),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                await ref.read(pilotOperationsRepositoryProvider).upsertStudentFeeAccount(
                      institutionId: widget.institutionId,
                      studentId: studentId,
                      academicYearId: years.first.id,
                      currencyCode: currency,
                      addChargeAmount: double.tryParse(chargeCtrl.text.trim()) ?? 0.0,
                      addDiscountAmount: double.tryParse(discountCtrl.text.trim()) ?? 0.0,
                      isExempted: isExempt ? true : null,
                      exemptionReason: exemptReasonCtrl.text.trim().isEmpty ? null : exemptReasonCtrl.text.trim(),
                      actorUserId: widget.currentUserId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
    chargeCtrl.dispose();
    discountCtrl.dispose();
    exemptReasonCtrl.dispose();
  }

  Future<void> _openRecordPaymentDialog(StudentFeeAccountEntity acct, String studentName) async {
    final s = SeasStrings.of(context);
    final amountCtrl = TextEditingController(text: acct.balanceDue > 0 ? acct.balanceDue.toStringAsFixed(0) : '');
    final bankCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    var method = 'cash';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('${s.t("تسجيل دفعة رسوم", "Record Tuition Payment")} — $studentName'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment<String>(value: 'cash', icon: const Icon(Icons.payments_outlined), label: Text(s.t('نقدي (Cash)', 'Cash'))),
                      ButtonSegment<String>(value: 'bank_transfer', icon: const Icon(Icons.account_balance_outlined), label: Text(s.t('تحويل بنكي', 'Bank Transfer'))),
                    ],
                    selected: <String>{method},
                    onSelectionChanged: (sel) => setDlg(() => method = sel.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: '${s.t("المبلغ", "Amount")} (${acct.currencyCode}) *'),
                  ),
                  if (method == 'bank_transfer') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: bankCtrl,
                      decoration: InputDecoration(labelText: s.t('اسم البنك / الصرافة', 'Bank / Exchange Name')),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: refCtrl,
                      decoration: InputDecoration(labelText: s.t('رقم مرجع الحوالة / الإشعار', 'Transfer Reference #')),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: notesCtrl,
                    decoration: InputDecoration(labelText: s.t('ملاحظات (اختياري)', 'Notes')),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                final amt = double.tryParse(amountCtrl.text.trim()) ?? 0.0;
                if (amt <= 0) return;
                await ref.read(pilotOperationsRepositoryProvider).recordTuitionPayment(
                      institutionId: widget.institutionId,
                      accountId: acct.id,
                      studentId: acct.studentId,
                      amount: amt,
                      currencyCode: acct.currencyCode,
                      paymentMethod: method,
                      bankName: bankCtrl.text.trim().isEmpty ? null : bankCtrl.text.trim(),
                      transferReference: refCtrl.text.trim().isEmpty ? null : refCtrl.text.trim(),
                      notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
                      recordedBy: widget.currentUserId,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: Text(s.t('حفظ الدفعة للاعتماد', 'Submit Payment')),
            ),
          ],
        ),
      ),
    );
    amountCtrl.dispose();
    bankCtrl.dispose();
    refCtrl.dispose();
    notesCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SeasStrings.of(context);
    final tokens = SeasTheme.tokensOf(context);
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    final studentRepo = ref.watch(studentRepositoryProvider);
    final instRepo = ref.watch(institutionalRepositoryProvider);

    return StreamBuilder<List<AcademicYearEntity>>(
      stream: instRepo.watchAcademicYears(widget.institutionId),
      builder: (context, yearsSnap) {
        final years = yearsSnap.data ?? const <AcademicYearEntity>[];
        return StreamBuilder<List<StudentEntity>>(
          stream: studentRepo.watchStudents(widget.institutionId),
          builder: (context, stuSnap) {
            final students = stuSnap.data ?? const <StudentEntity>[];
            final stuMap = {for (final st in students) st.id: st};
            return StreamBuilder<List<StudentFeeAccountEntity>>(
              stream: pilotRepo.watchFeeAccounts(widget.institutionId),
              builder: (context, acctSnap) {
                final accounts = acctSnap.data ?? const <StudentFeeAccountEntity>[];
                return StreamBuilder<List<StudentFeePaymentEntity>>(
                  stream: pilotRepo.watchFeePayments(widget.institutionId),
                  builder: (context, paySnap) {
                    final payments = paySnap.data ?? const <StudentFeePaymentEntity>[];
                    return Column(
                      children: [
                        Material(
                          color: tokens.cardSurface,
                          child: TabBar(
                            controller: _tabCtrl,
                            tabs: [
                              Tab(
                                icon: const Icon(Icons.account_balance_wallet_outlined),
                                text: s.t('حسابات الرسوم (${accounts.length})', 'Fee Accounts (${accounts.length})'),
                              ),
                              Tab(
                                icon: const Icon(Icons.receipt_long_outlined),
                                text: s.t('الدفعات والإيصالات (${payments.length})', 'Payments (${payments.length})'),
                              ),
                              if (widget.canManageResultPolicy)
                                Tab(
                                  icon: const Icon(Icons.policy_outlined),
                                  text: s.t('سياسة حجب النتائج', 'Result Access Policy'),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: TabBarView(
                            controller: _tabCtrl,
                            children: [
                              _buildAccountsTab(s, tokens, accounts, students, stuMap, years),
                              _buildPaymentsTab(s, tokens, payments, stuMap),
                              if (widget.canManageResultPolicy) _buildPolicyTab(s, tokens, students, stuMap),
                            ],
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
  }

  Widget _buildAccountsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<StudentFeeAccountEntity> accounts,
    List<StudentEntity> students,
    Map<String, StudentEntity> stuMap,
    List<AcademicYearEntity> years,
  ) {
    final classOptions = <String>{
      'ALL',
      for (final a in accounts)
        if ((stuMap[a.studentId]?.classSection ?? '').trim().isNotEmpty)
          stuMap[a.studentId]!.classSection!.trim(),
    }.toList();
    final activeClassFilter = classOptions.contains(_feeClassFilter) ? _feeClassFilter : 'ALL';

    final q = _accountQuery.trim().toLowerCase();
    final filteredAccounts = accounts.where((a) {
      final st = stuMap[a.studentId];
      if (activeClassFilter != 'ALL' && (st?.classSection?.trim() ?? '') != activeClassFilter) {
        return false;
      }
      if (_feeStatusFilter == 'paid' && !(a.accountStatus == 'clear' || a.accountStatus == 'paid')) {
        return false;
      }
      if (_feeStatusFilter == 'due' && (a.isExempted || a.balanceDue <= 0)) {
        return false;
      }
      if (_feeStatusFilter == 'exempted' && !a.isExempted) {
        return false;
      }
      if (q.isEmpty) return true;
      final name = st?.fullName.toLowerCase() ?? '';
      final num = st?.academicNumber.toLowerCase() ?? '';
      final cls = st?.classSection?.toLowerCase() ?? '';
      return name.contains(q) || num.contains(q) || cls.contains(q);
    }).toList();

    var totalCharged = 0.0;
    var totalPaid = 0.0;
    var totalDue = 0.0;
    for (final a in filteredAccounts) {
      totalCharged += a.totalCharged;
      totalPaid += a.totalPaid;
      totalDue += a.balanceDue;
    }
    final collectionPct = totalCharged > 0 ? ((totalPaid / totalCharged) * 100).clamp(0, 100) : 0.0;
    final displayCurrency = filteredAccounts.isNotEmpty ? filteredAccounts.first.currencyCode : 'YER';

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                s.t('حسابات الرسوم الدراسية للطلاب (${filteredAccounts.length})',
                    'Student Tuition Accounts (${filteredAccounts.length})'),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              if (widget.canManageFees)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final units = await ref
                            .read(institutionalRepositoryProvider)
                            .watchAcademicUnits(widget.institutionId)
                            .first;
                        if (!mounted) return;
                        unawaited(
                          _openBatchGenerateDialog(
                            years: years,
                            units: units.where((u) => u.unitLevel != 'stage').toList(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.layers_outlined),
                      label: Text(s.t('إصدار رسوم جماعية', 'Batch Generate')),
                    ),
                    FilledButton.icon(
                      onPressed: () => unawaited(_openAddChargeDialog(students: students, years: years)),
                      icon: const Icon(Icons.add),
                      label: Text(s.t('إضافة رسوم / إعفاء', 'Add Fee / Exemption')),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Financial Summary KPI Strip
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _feeKpiTile(
                tokens,
                label: s.t('إجمالي المستحق', 'Total Billed'),
                value: '${totalCharged.toStringAsFixed(0)} $displayCurrency',
                color: tokens.primaryNavy,
              ),
              _feeKpiTile(
                tokens,
                label: s.t('إجمالي المحصّل', 'Total Collected'),
                value: '${totalPaid.toStringAsFixed(0)} $displayCurrency',
                color: tokens.success,
              ),
              _feeKpiTile(
                tokens,
                label: s.t('المتبقي للتحصيل', 'Outstanding'),
                value: '${totalDue.toStringAsFixed(0)} $displayCurrency',
                color: totalDue > 0 ? tokens.warning : tokens.success,
              ),
              _feeKpiTile(
                tokens,
                label: s.t('نسبة التحصيل', 'Collection %'),
                value: '${collectionPct.toStringAsFixed(1)}%',
                color: tokens.tealAccent,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _accountSearchCtrl,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: s.t('ابحث باسم الطالب أو الرقم أو الصف...', 'Search student, ID, or class...'),
                    suffixIcon: _accountQuery.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _accountSearchCtrl.clear();
                              setState(() => _accountQuery = '');
                            },
                          ),
                  ),
                  onChanged: (v) => setState(() => _accountQuery = v),
                ),
              ),
              if (classOptions.length > 1)
                SizedBox(
                  width: 210,
                  child: DropdownButtonFormField<String>(
                    value: activeClassFilter,
                    isDense: true,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: s.t('الصف / الشعبة', 'Class / Section')),
                    items: [
                      DropdownMenuItem<String>(value: 'ALL', child: Text(s.t('جميع الصفوف', 'All Classes'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      for (final c in classOptions.where((x) => x != 'ALL'))
                        DropdownMenuItem<String>(value: c, child: Text(c, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _feeClassFilter = v);
                    },
                  ),
                ),
              for (final stOpt in <(String, String)>[
                ('ALL', s.t('الكل', 'All')),
                ('due', s.t('متبقي', 'Due')),
                ('paid', s.t('مسدّد', 'Paid')),
                ('exempted', s.t('معفى', 'Exempt')),
              ])
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(stOpt.$2, style: const TextStyle(fontSize: 12)),
                  selected: _feeStatusFilter == stOpt.$1,
                  onSelected: (_) => setState(() => _feeStatusFilter = stOpt.$1),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filteredAccounts.isEmpty
                ? Center(child: Text(s.t('لا توجد حسابات رسوم مطابقة.', 'No matching student fee accounts.')))
                : ListView.separated(
                    itemCount: filteredAccounts.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, idx) {
                      final a = filteredAccounts[idx];
                      final stName = stuMap[a.studentId]?.fullName ?? a.studentId;
                      return Card(
                        child: ListTile(
                          title: Text(stName, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            '${s.t("المستحق", "Charged")}: ${a.totalCharged.toStringAsFixed(0)} • '
                            '${s.t("الخصم", "Discount")}: ${a.totalDiscounts.toStringAsFixed(0)} • '
                            '${s.t("المدفوع", "Paid")}: ${a.totalPaid.toStringAsFixed(0)} • '
                            '${s.t("المتبقي", "Balance")}: ${a.balanceDue.toStringAsFixed(0)} ${a.currencyCode}',
                          ),
                          trailing: Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Chip(
                                label: Text(_accountStatusLabel(s, a.accountStatus, a.isExempted)),
                                backgroundColor: a.accountStatus == 'clear' || a.isExempted
                                    ? tokens.success.withAlpha(30)
                                    : tokens.warning.withAlpha(30),
                              ),
                              if (widget.canRecordPayments && !a.isExempted)
                                FilledButton.tonalIcon(
                                  onPressed: () => unawaited(_openRecordPaymentDialog(a, stName)),
                                  icon: const Icon(Icons.payments_outlined, size: 16),
                                  label: Text(s.t('تسجيل دفعة', 'Pay')),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _feeKpiTile(
    SeasTokens tokens, {
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.cardSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: tokens.textSecondary)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color),
          ),
        ],
      ),
    );
  }

  String _accountStatusLabel(SeasStrings s, String status, bool exempted) {
    if (exempted || status == 'exempted') return s.t('معفى', 'Exempted');
    return switch (status) {
      'clear' || 'paid' => s.t('مسدّد بالكامل', 'Paid'),
      'partial' => s.t('مسدّد جزئياً', 'Partial'),
      'overdue' => s.t('متأخر', 'Overdue'),
      'unpaid' || 'due' => s.t('غير مسدّد', 'Unpaid'),
      _ => status,
    };
  }

  String _paymentStatusLabel(SeasStrings s, String status) {
    if (status.startsWith('pending_server_')) return s.t('بانتظار التأكيد', 'Pending Confirmation');
    return switch (status) {
      'verified' => s.t('معتمد', 'Verified'),
      'pending' || 'submitted' => s.t('قيد المراجعة', 'Pending Review'),
      'rejected' => s.t('مرفوض', 'Rejected'),
      'reversed' => s.t('معكوس', 'Reversed'),
      _ => status,
    };
  }

  String _paymentMethodLabel(SeasStrings s, String method) => switch (method) {
        'cash' => s.t('نقداً', 'Cash'),
        'bank_transfer' => s.t('تحويل بنكي', 'Bank Transfer'),
        _ => method,
      };

  Widget _buildPaymentsTab(
    SeasStrings s,
    SeasTokens tokens,
    List<StudentFeePaymentEntity> payments,
    Map<String, StudentEntity> stuMap,
  ) {
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: payments.isEmpty
          ? Center(child: Text(s.t('لا توجد دفعات مسجلة بعد.', 'No tuition payments recorded yet.')))
          : ListView.separated(
              itemCount: payments.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, idx) {
                final p = payments[idx];
                final stName = stuMap[p.studentId]?.fullName ?? p.studentId;
                final isPending = p.paymentStatus == 'pending' || p.paymentStatus == 'submitted';
                final isAwaitingServer = p.paymentStatus.startsWith('pending_server_');
                return Card(
                  child: ListTile(
                    leading: Icon(
                      p.paymentMethod == 'cash' ? Icons.payments_outlined : Icons.account_balance_outlined,
                      color: tokens.primaryNavy,
                    ),
                    title: Text('$stName — ${p.amount.toStringAsFixed(0)} ${p.currencyCode} (${_paymentMethodLabel(s, p.paymentMethod)})'),
                    subtitle: Text(
                      '${s.t("الحالة", "Status")}: ${_paymentStatusLabel(s, p.paymentStatus)}'
                      '${p.receiptNumber != null ? " • ${s.t("رقم الإيصال", "Receipt")}: ${p.receiptNumber}" : ""}'
                      '${p.bankName != null ? " • ${p.bankName} (${p.transferReference ?? ""})" : ""}',
                    ),
                    trailing: isPending && widget.canApprovePayments
                        ? Wrap(
                            spacing: 6,
                            children: [
                              FilledButton(
                                onPressed: () async {
                                  final messenger = ScaffoldMessenger.of(context);
                                  try {
                                    await pilotRepo.verifyTuitionPayment(
                                      paymentId: p.id,
                                      verifierUserId: widget.currentUserId,
                                      isInstitutionOwner: widget.isInstitutionOwner,
                                      approve: true,
                                    );
                                  } catch (e) {
                                    if (!mounted) return;
                                    messenger.showSnackBar(
                                      SnackBar(content: Text(UserFriendlyErrors.formatFor(e, s))),
                                    );
                                  }
                                },
                                child: Text(s.t('اعتماد وإصدار إيصال', 'Verify & Receipt')),
                              ),
                              OutlinedButton(
                                onPressed: () => unawaited(
                                  pilotRepo.verifyTuitionPayment(
                                    paymentId: p.id,
                                    verifierUserId: widget.currentUserId,
                                    isInstitutionOwner: widget.isInstitutionOwner,
                                    approve: false,
                                    reason: 'Rejected by approver',
                                  ),
                                ),
                                child: Text(s.t('رفض', 'Reject')),
                              ),
                            ],
                          )
                        : Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Chip(
                                label: Text(_paymentStatusLabel(s, p.paymentStatus)),
                                backgroundColor: isAwaitingServer
                                    ? tokens.warning.withAlpha(35)
                                    : null,
                              ),
                              if (p.paymentStatus == 'verified' && widget.canApprovePayments)
                                OutlinedButton.icon(
                                  onPressed: () => unawaited(_openReversePaymentDialog(p)),
                                  icon: const Icon(Icons.undo, size: 16),
                                  label: Text(s.t('عكس بتدقيق', 'Reverse')),
                                ),
                            ],
                          ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildPolicyTab(
    SeasStrings s,
    SeasTokens tokens,
    List<StudentEntity> students,
    Map<String, StudentEntity> stuMap,
  ) {
    final pilotRepo = ref.watch(pilotOperationsRepositoryProvider);
    return StreamBuilder<ResultAccessPolicyEntity?>(
      stream: pilotRepo.watchResultAccessPolicy(widget.institutionId),
      builder: (context, polSnap) {
        final pol = polSnap.data;
        if (!_policyHydrated && pol != null) {
          _policyHydrated = true;
          _policyMode = pol.policyMode;
          _policyIsActive = pol.isActive;
          _policyThresholdCtrl.text = pol.minArrearsAmount.toStringAsFixed(0);
        }

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: tokens.tealAccent.withAlpha(20),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  s.t(
                    'ضمان أكاديمي صارم: هذه السياسة الاختيارية تتحكم في عرض نتيجة الاختبار فقط ولا تحذف أو تعدّل أي درجة، ولا تحجب أبداً الحضور أو الواجبات أو المواد التعليمية.',
                    'Strict Academic Safeguard: Optional result-access policy ONLY controls result visibility, NEVER alters/deletes grades, and NEVER blocks attendance, homework, or learning materials.',
                  ),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      title: Text(s.t('تفعيل سياسة عرض النتائج المرتبطة بالرسوم', 'Enable Optional Fee-Based Result Access Policy')),
                      value: _policyIsActive,
                      onChanged: (v) => setState(() => _policyIsActive = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: _policyMode,
                      decoration: InputDecoration(labelText: s.t('نمط السياسة', 'Policy Mode')),
                      items: [
                        DropdownMenuItem<String>(value: 'unrestricted', child: Text(s.t('غير مقيد (افتراضي)', 'Unrestricted (Default)'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'warning_banner', child: Text(s.t('عرض النتيجة مع تنبيه مالي لطيف', 'Show Result + Financial Reminder Banner'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'custom_threshold', child: Text(s.t('حجب عند تجاوز حد متأخرات محدد', 'Hold Above Arrears Threshold'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem<String>(value: 'hold_specific_exams', child: Text(s.t('حجب اختبارات محددة فقط', 'Hold Specific Exams Only'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _policyMode = v);
                      },
                    ),
                    if (_policyMode == 'custom_threshold') ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _policyThresholdCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(labelText: s.t('الحد الأدنى للمتأخرات للحجب', 'Minimum Arrears Threshold')),
                      ),
                    ],
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final savedMsg = s.t('تم حفظ سياسة عرض النتائج ✓', 'Result access policy saved ✓');
                        await pilotRepo.saveResultAccessPolicy(
                          institutionId: widget.institutionId,
                          policyMode: _policyMode,
                          minArrearsAmount: double.tryParse(_policyThresholdCtrl.text.trim()) ?? 0.0,
                          bannerMessageAr: 'يرجى مراجعة الإدارة المالية لتسوية الرسوم الدراسية المستحقة.',
                          bannerMessageEn: 'Please contact school finance regarding outstanding tuition balance.',
                          isActive: _policyIsActive,
                          actorUserId: widget.currentUserId,
                        );
                        if (!mounted) return;
                        messenger.showSnackBar(SnackBar(content: Text(savedMsg)));
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: Text(s.t('حفظ السياسة', 'Save Policy')),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            StreamBuilder<List<StudentResultHoldEntity>>(
              stream: pilotRepo.watchStudentResultHolds(widget.institutionId),
              builder: (context, holdsSnap) {
                final holds = holdsSnap.data ?? const <StudentResultHoldEntity>[];
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('سجل حالات الحجب والاستثناءات الإدارية (${holds.length})',
                              'Per-Student Holds & Administrative Exemptions (${holds.length})'),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        for (final h in holds)
                          ListTile(
                            dense: true,
                            title: Text(stuMap[h.studentId]?.fullName ?? h.studentId),
                            subtitle: Text('${h.holdStatus} • ${h.reason}'),
                            trailing: h.holdStatus == 'active'
                                ? TextButton(
                                    onPressed: () => unawaited(
                                      pilotRepo.setStudentResultHoldStatus(
                                        institutionId: widget.institutionId,
                                        studentId: h.studentId,
                                        examId: h.examId,
                                        holdStatus: 'exempted',
                                        reason: 'استثناء إداري معتمد',
                                        actorUserId: widget.currentUserId,
                                      ),
                                    ),
                                    child: Text(s.t('منح استثناء', 'Exempt')),
                                  )
                                : null,
                          ),
                      ],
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
