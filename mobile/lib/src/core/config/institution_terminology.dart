/// Universal Arabic institutional terminology adapting seamlessly across
/// Schools, Institutes, Universities/Colleges, Academies, and Training Centers.
enum InstitutionCategory {
  school('SCHOOL', 'مدرسة'),
  institute('INSTITUTE', 'معهد'),
  university('UNIVERSITY', 'جامعة / كلية'),
  academy('ACADEMY', 'أكاديمية'),
  trainingCenter('TRAINING_CENTER', 'مركز تدريب');

  final String wireValue;
  final String labelAr;

  const InstitutionCategory(this.wireValue, this.labelAr);

  static InstitutionCategory fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    for (final item in values) {
      if (item.wireValue == normalized) return item;
    }
    return InstitutionCategory.school;
  }
}

/// Institution-aware terminology provider ensuring natural Arabic labels for every entity type.
final class InstitutionTerminology {
  final InstitutionCategory category;

  const InstitutionTerminology(this.category);

  factory InstitutionTerminology.fromWire(String? raw) =>
      InstitutionTerminology(InstitutionCategory.fromWire(raw));

  String get entityLabelAr => category.labelAr;

  String get learnerSingularAr => switch (category) {
        InstitutionCategory.school || InstitutionCategory.university => 'الطالب',
        InstitutionCategory.institute || InstitutionCategory.trainingCenter => 'المتدرّب',
        InstitutionCategory.academy => 'المتعلّم',
      };

  String get learnerPluralAr => switch (category) {
        InstitutionCategory.school || InstitutionCategory.university => 'الطلاب',
        InstitutionCategory.institute || InstitutionCategory.trainingCenter => 'المتدرّبون',
        InstitutionCategory.academy => 'المتعلّمون',
      };

  String get instructorLabelAr => switch (category) {
        InstitutionCategory.school => 'المعلّم',
        InstitutionCategory.university => 'عضو هيئة التدريس',
        InstitutionCategory.institute ||
        InstitutionCategory.academy ||
        InstitutionCategory.trainingCenter =>
          'المدرّب / المحاضر',
      };

  String get unitLabelAr => switch (category) {
        InstitutionCategory.school => 'الصف / الشعبة',
        InstitutionCategory.university => 'القسم / المستوى',
        InstitutionCategory.institute ||
        InstitutionCategory.academy ||
        InstitutionCategory.trainingCenter =>
          'الدورة / المجموعة',
      };

  String get subjectLabelAr => switch (category) {
        InstitutionCategory.school => 'المادة',
        InstitutionCategory.university => 'المقرر الدراسي',
        InstitutionCategory.institute ||
        InstitutionCategory.academy ||
        InstitutionCategory.trainingCenter =>
          'المادة / البرنامج',
      };

  String get guardianContactLabelAr => switch (category) {
        InstitutionCategory.school => 'جوال ولي الأمر (اختياري)',
        _ => 'جوال التواصل / ولي الأمر (اختياري)',
      };

  String get idNumberLabelAr => switch (category) {
        InstitutionCategory.school => 'الرقم الأكاديمي',
        InstitutionCategory.university => 'الرقم الجامعي',
        _ => 'الرقم التعريفي / التدريبي',
      };
}
