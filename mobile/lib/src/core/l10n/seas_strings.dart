import 'package:flutter/material.dart';

/// Bilingual Arabic (`ar`, RTL) & English (`en`, LTR) Commercial String Table for **SEAS OMR**.
///
/// Strictly enforces approved commercial terminology:
/// - **Student (`الطالب`)** and **Guardian (`ولي الأمر`)** inside one unified experience.
class SeasStrings {
  final Locale locale;

  const SeasStrings(this.locale);

  bool get isArabic => locale.languageCode == 'ar';

  static SeasStrings of(BuildContext context) {
    return Localizations.of<SeasStrings>(context, SeasStrings) ??
        const SeasStrings(Locale('ar'));
  }

  static const LocalizationsDelegate<SeasStrings> delegate = _SeasStringsDelegate();

  String t(String ar, String en) => isArabic ? ar : en;

  // Brand & App Identity
  String get appTitle => t('SEAS OMR — نظام أتمتة الاختبارات والتصحيح الذكي',
      'SEAS OMR — Smart Examination & Assessment System');
  String get tagline => t(
      'من إعداد الاختبار إلى النتيجة، دقة وثقة في كل خطوة.',
      'Exams. Simplified. Results. Trusted.');
  String get initializingSystem => t('جاري تهيئة منصة SEAS OMR...', 'Initializing SEAS OMR...');

  // Navigation & Core Modules
  String get navDashboard => t('لوحة التحكم', 'Dashboard');
  String get navStructure => t('الهيكل التعليمي', 'Academic Structure');
  String get navStudents => t('الطلاب وأولياء الأمور', 'Students & Guardians');
  String get navTeachers => t('المعلمون والتعيينات', 'Teachers & Assignments');
  String get navQuestionBank => t('بنك الأسئلة', 'Question Bank');
  String get navExams => t('الاختبارات', 'Examinations');
  String get navGrading => t('التصحيح OMR', 'OMR Grading');
  String get navReports => t('التقارير والنتائج', 'Results & Reports');
  String get navUsers => t('المستخدمون والصلاحيات', 'Users & RBAC');
  String get navSettings => t('إعدادات المؤسسة', 'Institution Settings');
  String get navAnnouncements => t('الإعلانات والتدقيق', 'Announcements & Audit');

  // Authentication
  String get loginTitle => t('تسجيل الدخول الموحّد', 'Unified Sign In');
  String get loginSubtitle => t(
      'منصة سحابية آمنة لإدارة المؤسسة، المعلمين، التصحيح، والطالب وولي الأمر',
      'Secure Cloud SaaS for Institution Administration, Teachers, Examiners, Students & Guardians');
  String get emailLabel => t('البريد الإلكتروني الرسمي', 'Official Email');
  String get passwordLabel => t('كلمة المرور', 'Password');
  String get signInCloud => t('تسجيل الدخول عبر السحابة (Supabase Auth)', 'Sign In via Cloud');
  String get signInOfflinePin => t('فتح الجلسة المحفوظة محلياً (أوفلاين)', 'Unlock Local Cached Session');
  String get signOut => t('تسجيل الخروج', 'Sign Out');
  String get switchLanguage => t('English (LTR)', 'العربية (RTL)');
  String get toggleTheme => t('تبديل المظهر', 'Toggle Theme');

  // Student & Guardian Unified Portal
  String get studentGuardianPortalTitle =>
      t('بوابة الطالب وولي الأمر', 'Student & Guardian Portal');
  String get tabProfile => t('الملف الأكاديمي', 'Academic Profile');
  String get tabSchedules => t('جدول الاختبارات', 'Exam Schedule');
  String get tabPublishedResults => t('النتائج المنشورة', 'Published Results');
  String get tabAnnouncements => t('الإعلانات', 'Announcements');
  String get switchStudent => t('اختر الطالب المتابَع', 'Select Linked Student');
  String get readOnlyBadge => t('صلاحية عرض فقط', 'Read-Only Access');
  String get noPublishedResults =>
      t('لا توجد نتائج منشورة ومعتمدة متاحة للعرض حالياً.', 'No approved published results available yet.');

  // Common Actions
  String get save => t('حفظ', 'Save');
  String get cancel => t('إلغاء', 'Cancel');
  String get add => t('إضافة', 'Add');
  String get edit => t('تعديل', 'Edit');
  String get search => t('بحث...', 'Search...');
  String get syncNow => t('مزامنة الآن', 'Sync Now');
}

class _SeasStringsDelegate extends LocalizationsDelegate<SeasStrings> {
  const _SeasStringsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ar' || locale.languageCode == 'en';

  @override
  Future<SeasStrings> load(Locale locale) async => SeasStrings(locale);

  @override
  bool shouldReload(covariant LocalizationsDelegate<SeasStrings> old) => false;
}
