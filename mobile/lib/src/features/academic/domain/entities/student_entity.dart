/// Pure domain entity representing a School or Training Institute.
class InstitutionEntity {
  final String id;
  final String code;
  final String name;
  final String institutionType; // SCHOOL | INSTITUTE
  final String? academicYear;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String syncStatus;

  const InstitutionEntity({
    required this.id,
    required this.code,
    required this.name,
    this.institutionType = 'SCHOOL',
    this.academicYear,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });
}

/// Pure domain entity representing a Student enrolled in an Institution.
class StudentEntity {
  final String id;
  final String institutionId;
  final String? academicUnitId;
  final String academicNumber;
  final String fullName;
  final String? classSection;
  final String? guardianPhone;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final DateTime? deletedAtUtc;
  final String syncStatus;

  const StudentEntity({
    required this.id,
    required this.institutionId,
    this.academicUnitId,
    required this.academicNumber,
    required this.fullName,
    this.classSection,
    this.guardianPhone,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.deletedAtUtc,
    this.syncStatus = 'pending',
  });

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'institution_id': institutionId,
        'academic_unit_id': academicUnitId,
        'academic_number': academicNumber,
        'full_name': fullName,
        'class_section': classSection,
        'guardian_phone': guardianPhone,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': deletedAtUtc?.toUtc().toIso8601String(),
      };
}
