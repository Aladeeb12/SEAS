import 'dart:convert';
import 'dart:typed_data';

/// Pure domain entity representing any Educational or Training Institution
/// (School, Institute, University/College, Academy, or Training Center).
class InstitutionEntity {
  final String id;
  final String code;
  final String name;
  final String institutionType; // SCHOOL | INSTITUTE | UNIVERSITY | ACADEMY | TRAINING_CENTER
  final String? academicYear;
  final String? logoBase64;
  final String? contactPhone;
  final String? contactEmail;
  final String? address;
  final bool portalEnabled;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final String syncStatus;

  const InstitutionEntity({
    required this.id,
    required this.code,
    required this.name,
    this.institutionType = 'SCHOOL',
    this.academicYear,
    this.logoBase64,
    this.contactPhone,
    this.contactEmail,
    this.address,
    this.portalEnabled = true,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.syncStatus = 'pending',
  });

  Uint8List? get logoBytes {
    if (logoBase64 == null || logoBase64!.trim().isEmpty) return null;
    try {
      return base64Decode(logoBase64!);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toSupabaseJson() => {
        'id': id,
        'code': code,
        'name': name,
        'institution_type': institutionType,
        'academic_year': academicYear,
        'logo_base64': logoBase64,
        'contact_phone': contactPhone,
        'contact_email': contactEmail,
        'address': address,
        'portal_enabled': portalEnabled,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

/// Pure domain entity representing a Learner / Student / Trainee enrolled in an Institution.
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
