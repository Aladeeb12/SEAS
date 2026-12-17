/// Supported educational institution categories for **SEAS OMR**.
///
/// Strictly uses standardized **Student (`الطالب`)** & **Guardian (`ولي الأمر`)**
/// terminology across all institution types.
enum InstitutionCategory {
  school('SCHOOL', 'مدرسة (ابتدائي / متوسط / ثانوي)', 'School'),
  institute('INSTITUTE', 'معهد تعليمي / متخصص', 'Institute'),
  university('UNIVERSITY', 'جامعة / كلية', 'University / College'),
  academy('ACADEMY', 'أكاديمية تعليمية', 'Academy'),
  trainingCenter('TRAINING_CENTER', 'مركز تدريبي', 'Training Center');

  final String wireValue;
  final String labelAr;
  final String labelEn;

  const InstitutionCategory(this.wireValue, this.labelAr, this.labelEn);

  static InstitutionCategory fromWire(String? raw) {
    final clean = (raw ?? '').trim().toUpperCase();
    for (final cat in values) {
      if (cat.wireValue == clean) return cat;
    }
    return InstitutionCategory.school;
  }
}
