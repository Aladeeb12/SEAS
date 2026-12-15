import React, { useEffect, useState } from 'react';
import {
  Users,
  BookOpenCheck,
  FileSpreadsheet,
  Printer,
  FilePlus2,
  ArrowLeft,
  Server,
  Building2,
} from 'lucide-react';
import { apiFetch } from '../api/client';
import { DashboardStats, Exam } from '../types';
import { NavPage } from '../components/Layout';
import { WorkflowStepper } from '../components/WorkflowStepper';

interface DashboardPageProps {
  onNavigate: (page: NavPage) => void;
}

export const DashboardPage: React.FC<DashboardPageProps> = ({ onNavigate }) => {
  const [stats, setStats] = useState<DashboardStats | null>(null);
  const [exams, setExams] = useState<Exam[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    Promise.all([
      apiFetch<DashboardStats>('/api/dashboard/stats'),
      apiFetch<Exam[]>('/api/exams'),
    ])
      .then(([s, ex]) => {
        setStats(s);
        setExams(ex);
      })
      .finally(() => setLoading(false));
  }, []);

  const cards = [
    {
      label: 'إجمالي الطلاب المسجّلين',
      value: stats?.students_count ?? 0,
      icon: Users,
      color: 'bg-blue-50 text-blue-700 border-blue-200',
      target: 'students' as NavPage,
    },
    {
      label: 'بنك الأسئلة الموضوعية',
      value: stats?.questions_count ?? 0,
      icon: BookOpenCheck,
      color: 'bg-teal-50 text-teal-700 border-teal-200',
      target: 'questions' as NavPage,
    },
    {
      label: 'الاختبارات المنشأة',
      value: stats?.exams_count ?? 0,
      icon: FileSpreadsheet,
      color: 'bg-indigo-50 text-indigo-700 border-indigo-200',
      target: 'exams' as NavPage,
    },
    {
      label: 'أوراق الإجابة (QR)',
      value: stats?.answer_sheets_count ?? 0,
      icon: Printer,
      color: 'bg-amber-50 text-amber-700 border-amber-200',
      target: 'exams' as NavPage,
    },
  ];

  return (
    <div className="space-y-6">
      <WorkflowStepper
        activeStep={1}
        onSelectStep={(step) => {
          if (step === 1) onNavigate('create-exam');
          if (step === 2) onNavigate('exams');
          if (step === 3) onNavigate('omr-scanner');
        }}
      />

      {/* Hero banner */}
      <div className="bg-gradient-to-l from-[#1B365D] to-[#23487a] text-white rounded-2xl p-6 flex flex-col md:flex-row items-start md:items-center justify-between gap-4 shadow-sm">
        <div>
          <div className="flex items-center gap-2 text-teal-300 text-xs font-bold mb-1">
            <Building2 className="w-4 h-4" />
            <span>
              {stats?.institution_type === 'INSTITUTE' ? 'وضع المعاهد التدريبية' : 'وضع المدارس'}
            </span>
          </div>
          <h2 className="text-2xl font-extrabold">{stats?.institution_name || 'لوحة تحكم SEAS'}</h2>
          <p className="text-slate-200 text-sm mt-1">
            ابدأ في 3 خطوات بسيطة: أنشئ الاختبار ← اطبع الأوراق برمز QR ← استعرض التقارير وتحليل الصعوبة.
          </p>
        </div>

        <button
          type="button"
          onClick={() => onNavigate('create-exam')}
          className="inline-flex items-center gap-2 bg-teal-500 hover:bg-teal-600 text-white font-bold px-5 py-3 rounded-xl shadow-sm transition shrink-0 cursor-pointer"
        >
          <FilePlus2 className="w-5 h-5" />
          <span>إنشاء اختبار جديد</span>
        </button>
      </div>

      {/* KPI cards */}
      <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
        {cards.map((c) => {
          const Icon = c.icon;
          return (
            <button
              key={c.label}
              type="button"
              onClick={() => onNavigate(c.target)}
              className="bg-white border border-slate-200 rounded-2xl p-5 text-right hover:border-[#1B365D]/40 hover:shadow-md transition cursor-pointer"
            >
              <div className="flex items-center justify-between mb-3">
                <span className={`p-2.5 rounded-xl border ${c.color}`}>
                  <Icon className="w-5 h-5" />
                </span>
                <ArrowLeft className="w-4 h-4 text-slate-400" />
              </div>
              <div className="text-3xl font-extrabold text-[#1B365D]">
                {loading ? '...' : c.value}
              </div>
              <div className="text-sm text-slate-600 font-semibold mt-1">{c.label}</div>
            </button>
          );
        })}
      </div>

      {/* Bottom 2-column summary */}
      <div className="grid grid-cols-1 lg:grid-cols-3 gap-5">
        <div className="lg:col-span-2 bg-white border border-slate-200 rounded-2xl p-5 shadow-xs">
          <div className="flex items-center justify-between mb-4">
            <h3 className="font-bold text-lg text-[#1B365D]">أحدث الاختبارات المولّدة</h3>
            <button
              type="button"
              onClick={() => onNavigate('exams')}
              className="text-xs font-bold text-teal-700 hover:underline cursor-pointer"
            >
              عرض الكل وطباعة PDF
            </button>
          </div>

          {exams.length === 0 ? (
            <div className="text-center py-10 bg-slate-50 rounded-xl border border-dashed border-slate-300">
              <p className="text-slate-600 font-semibold mb-3">لم يتم إنشاء اختبارات بعد</p>
              <button
                type="button"
                onClick={() => onNavigate('create-exam')}
                className="inline-flex items-center gap-2 bg-[#1B365D] text-white text-sm font-bold px-4 py-2 rounded-xl cursor-pointer"
              >
                <FilePlus2 className="w-4 h-4" />
                <span>أنشئ أول اختبار الآن</span>
              </button>
            </div>
          ) : (
            <div className="divide-y divide-slate-100">
              {exams.slice(0, 5).map((ex) => (
                <div key={ex.id} className="py-3 flex items-center justify-between gap-3">
                  <div>
                    <div className="font-bold text-slate-900">{ex.title}</div>
                    <div className="text-xs text-slate-500 mt-0.5">
                      {ex.subject_name} • {ex.academic_unit_name} • {ex.exam_date}
                    </div>
                  </div>
                  <div className="flex items-center gap-2 text-xs">
                    <span className="px-2.5 py-1 rounded-full bg-teal-50 text-teal-700 font-bold">
                      {ex.versions.length} نماذج
                    </span>
                    <span className="px-2.5 py-1 rounded-full bg-slate-100 text-slate-700 font-bold">
                      {ex.student_count} ورقة QR
                    </span>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>

        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex items-center gap-2 text-[#1B365D] font-bold text-lg">
            <Server className="w-5 h-5 text-teal-600" />
            <span>حالة التشغيل المحلي</span>
          </div>
          <div className="space-y-2.5 text-sm">
            <div className="flex justify-between py-2 border-b border-slate-100">
              <span className="text-slate-500">القاعدة المحلية المستقلة</span>
              <span className="font-mono text-xs font-bold text-slate-800">{stats?.db_file || 'tenant.db'}</span>
            </div>
            <div className="flex justify-between py-2 border-b border-slate-100">
              <span className="text-slate-500">المدرسون المسجّلون</span>
              <span className="font-bold text-slate-800">{stats?.teachers_count ?? 0}</span>
            </div>
            <div className="flex justify-between py-2 border-b border-slate-100">
              <span className="text-slate-500">الوحدات الأكاديمية</span>
              <span className="font-bold text-slate-800">{stats?.academic_units_count ?? 0}</span>
            </div>
            <div className="flex justify-between py-2 border-b border-slate-100">
              <span className="text-slate-500">المواد الدراسية</span>
              <span className="font-bold text-slate-800">{stats?.subjects_count ?? 0}</span>
            </div>
            <div className="flex justify-between py-2">
              <span className="text-slate-500">حالة العمل دون إنترنت</span>
              <span className="font-bold text-emerald-700">جاهز 100%</span>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
};
