import 'dart:convert';
import 'dart:typed_data';

/// Pure domain entity representing an Educational Institution (`public.institutions`).
class InstitutionEntity {
  final String id;
  final String code;
  final String name;
  final String institutionType; // SCHOOL | INSTITUTE | UNIVERSITY | ACADEMY | TRAINING_CENTER
  final String? academicYear;
  final String? logoBase64;
  final String primaryColor;
  final String secondaryColor;
  final String accentColor;
  final String defaultLocale; // ar | en
  final String subscriptionStatus; // trial | active | grace_period | suspended | expired
  final String? contactPhone;
  final String? contactEmail;
  final String? address;
  final bool portalEnabled;
  final bool feesEnabled;
  final String feeAdmissionPolicy; // allow | require_fee_setup | block_unpaid_entry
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
    this.primaryColor = '#10283F',
    this.secondaryColor = '#1C4963',
    this.accentColor = '#20B89A',
    this.defaultLocale = 'ar',
    this.subscriptionStatus = 'active',
    this.contactPhone,
    this.contactEmail,
    this.address,
    this.portalEnabled = true,
    this.feesEnabled = false,
    this.feeAdmissionPolicy = 'allow',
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

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'code': code,
        'name': name,
        'institution_type': institutionType,
        'academic_year': academicYear,
        'logo_base64': logoBase64,
        'primary_color': primaryColor,
        'secondary_color': secondaryColor,
        'accent_color': accentColor,
        'default_locale': defaultLocale,
        'subscription_status': subscriptionStatus,
        'contact_phone': contactPhone,
        'contact_email': contactEmail,
        'address': address,
        'portal_enabled': portalEnabled,
        'fees_enabled': feesEnabled,
        'fee_admission_policy': feeAdmissionPolicy,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': null,
      };
}

/// Pure domain entity representing a Student enrolled in an Institution (`public.students`).
class StudentEntity {
  final String id;
  final String institutionId;
  final String? academicUnitId;
  final String? userId;
  final String academicNumber;
  final String? seatingNumber;
  final String fullName;
  final String? classSection;
  final String? guardianPhone;
  final String enrollmentStatus; // active | pending_fee | archived | transferred | graduated
  final String? qrIdentityCode;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final DateTime? deletedAtUtc;
  final String syncStatus;

  const StudentEntity({
    required this.id,
    required this.institutionId,
    this.academicUnitId,
    this.userId,
    required this.academicNumber,
    this.seatingNumber,
    required this.fullName,
    this.classSection,
    this.guardianPhone,
    this.enrollmentStatus = 'active',
    this.qrIdentityCode,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    this.deletedAtUtc,
    this.syncStatus = 'pending',
  });

  bool get isArchived => enrollmentStatus == 'archived';
  bool get isPendingFee => enrollmentStatus == 'pending_fee';

  Map<String, dynamic> toSupabaseJson() => <String, dynamic>{
        'id': id,
        'institution_id': institutionId,
        'academic_unit_id': academicUnitId,
        'user_id': userId,
        'academic_number': academicNumber,
        'seating_number': seatingNumber,
        'full_name': fullName,
        'class_section': classSection,
        'guardian_phone': guardianPhone,
        'enrollment_status': enrollmentStatus,
        'qr_identity_code': qrIdentityCode,
        'created_at': createdAtUtc.toUtc().toIso8601String(),
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': deletedAtUtc?.toUtc().toIso8601String(),
      };
}


/// Validated student data staged for an atomic roster import.
class StudentImportDraft {
  final String academicNumber;
  final String fullName;
  final String? seatingNumber;
  final String? classSection;
  final String? academicUnitId;
  final String? guardianPhone;

  const StudentImportDraft({
    required this.academicNumber,
    required this.fullName,
    this.seatingNumber,
    this.classSection,
    this.academicUnitId,
    this.guardianPhone,
  });
}
