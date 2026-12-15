export type UserRole = 'ADMIN' | 'TEACHER' | 'GRADER' | 'STUDENT_PARENT';
export type InstitutionType = 'SCHOOL' | 'INSTITUTE';
export type QuestionType = 'TRUE_FALSE' | 'MCQ';
export type GradingMode = 'AUTO' | 'MANUAL';

export interface Institution {
  id: string;
  institution_username: string;
  name: string;
  institution_type: InstitutionType;
  director_name?: string | null;
  phone?: string | null;
  city?: string | null;
  address?: string | null;
  academic_year?: string | null;
  logo_url?: string | null;
  enable_student_portal: boolean;
  profile_completed: boolean;
  external_sync_url?: string | null;
  external_sync_enabled: boolean;
  last_external_sync_at?: string | null;
  created_at: string;
}

export interface User {
  id: string;
  institution_id: string;
  full_name: string;
  username: string;
  role: UserRole;
  permissions: Record<string, boolean>;
  linked_student_id?: string | null;
  linked_student_name?: string | null;
  is_active: boolean;
  created_at: string;
}

export interface TenantPublicInfo {
  institution_username: string;
  display_name: string;
  institution_type: string;
}

export interface PermissionDef {
  key: string;
  label: string;
}

export interface AcademicUnit {
  id: string;
  institution_id: string;
  parent_unit_id?: string | null;
  name: string;
  unit_level: 'stage' | 'grade' | 'section' | 'program' | 'level' | 'group';
  student_count: number;
  subject_count: number;
}

export interface Subject {
  id: string;
  academic_unit_id: string;
  academic_unit_name?: string | null;
  name: string;
  code?: string | null;
  question_count: number;
}

export interface TeacherAssignment {
  id: string;
  subject_id: string;
  subject_name: string;
  academic_unit_id: string;
  academic_unit_name: string;
}

export interface Teacher {
  id: string;
  full_name: string;
  username: string;
  is_active: boolean;
  permissions: Record<string, boolean>;
  assignments: TeacherAssignment[];
}

export interface Student {
  id: string;
  academic_unit_id: string;
  academic_unit_name?: string | null;
  student_code: string;
  full_name: string;
  guardian_phone?: string | null;
  has_portal_account: boolean;
  portal_username?: string | null;
  created_at: string;
}

export interface Question {
  id: string;
  subject_id: string;
  subject_name?: string | null;
  question_type: QuestionType;
  stem_text: string;
  options: Record<string, string>;
  correct_key: string;
  default_weight: number;
  created_at: string;
}

export interface ExamVersionSummary {
  id: string;
  version_code: string;
  version_label_ar: string;
  question_count: number;
  section1_count: number;
  section2_count: number;
  sheet_count: number;
  answer_key: Record<string, { section: number; question_id: string; correct: string; type: string; marks: number }>;
}

export interface Exam {
  id: string;
  title: string;
  subject_id: string;
  subject_name?: string | null;
  academic_unit_id: string;
  academic_unit_name?: string | null;
  teacher_name?: string | null;
  exam_date: string;
  grading_mode: GradingMode;
  section1_total_marks: number;
  section2_total_marks: number;
  total_marks: number;
  status: string;
  shuffle_questions: boolean;
  shuffle_options: boolean;
  question_count: number;
  student_count: number;
  graded_count: number;
  versions: ExamVersionSummary[];
  created_at: string;
}

export interface DashboardStats {
  institution_username: string;
  institution_name: string;
  institution_type: InstitutionType;
  profile_completed: boolean;
  academic_units_count: number;
  subjects_count: number;
  teachers_count: number;
  students_count: number;
  questions_count: number;
  exams_count: number;
  answer_sheets_count: number;
  graded_sheets_count: number;
  pending_external_sync: number;
  db_file: string;
  lan_status: string;
}

export interface ImportResult {
  imported_count: number;
  skipped_count: number;
  errors: string[];
}

export interface ExamReport {
  exam_id: string;
  exam_title: string;
  subject_name: string;
  academic_unit_name: string;
  exam_date: string;
  total_marks: number;
  total_students: number;
  graded_students: number;
  average_percentage: number;
  highest_score: number;
  lowest_score: number;
  score_distribution: { label: string; count: number }[];
  grades: {
    sheet_id: string;
    student_id: string;
    student_code: string;
    student_name: string;
    version_code: string;
    version_label_ar: string;
    qr_payload: string;
    total_score: number;
    total_marks: number;
    percentage: number;
    correct_cnt: number;
    wrong_cnt: number;
    blank_cnt: number;
    double_mark_cnt: number;
    requires_review: boolean;
    sync_status: string;
    is_graded: boolean;
    scanned_at?: string | null;
  }[];
  difficulty_analysis: {
    index: number;
    question_id: string;
    question_type: string;
    stem_text: string;
    attempts: number;
    correct_count: number;
    wrong_count: number;
    blank_count: number;
    double_mark_count: number;
    correct_rate: number;
    difficulty_label: string;
  }[];
}

export interface BackupEntry {
  filename: string;
  size_bytes: number;
  created_at: string;
}
