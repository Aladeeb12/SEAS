import React, { useEffect, useState } from 'react';
import { Award, CheckCircle2, Clock, GraduationCap } from 'lucide-react';
import { apiFetch } from '../api/client';

interface PortalResponse {
  institution_name: string;
  student: {
    id: string;
    student_code: string;
    full_name: string;
    academic_unit_name: string;
  };
  results: {
    exam_id: string;
    exam_title: string;
    subject_name: string;
    exam_date: string;
    version_label_ar: string;
    is_graded: boolean;
    total_score: number;
    total_marks: number;
    percentage: number;
    section1_earned: number;
    section1_total: number;
    section2_earned: number;
    section2_total: number;
    correct_cnt: number;
    wrong_cnt: number;
  }[];
}

/**
 * Read-Only Student / Parent Results Portal (Req 4).
 */
export const StudentPortalPage: React.FC = () => {
  const [data, setData] = useState<PortalResponse | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    apiFetch<PortalResponse>('/api/portal/my-results')
      .then(setData)
      .catch((e) => setError(e.message));
  }, []);

  if (error) {
    return <div className="p-4 rounded-2xl bg-rose-50 border border-rose-200 text-rose-700 font-bold">{error}</div>;
  }

  if (!data) {
    return <div className="p-10 text-center text-slate-500">جاري تحميل نتائج الطالب...</div>;
  }

  return (
    <div className="space-y-6">
      <div className="bg-gradient-to-l from-[#1B365D] to-[#23487a] text-white rounded-2xl p-6 flex flex-col sm:flex-row items-start sm:items-center justify-between gap-4 shadow-sm">
        <div className="flex items-center gap-3">
          <div className="w-12 h-12 rounded-2xl bg-teal-500/20 border border-teal-400/40 flex items-center justify-center">
            <GraduationCap className="w-7 h-7 text-teal-300" />
          </div>
          <div>
            <div className="text-xs text-teal-300 font-bold">بوابة الطالب / ولي الأمر (عرض فقط)</div>
            <h2 className="text-2xl font-extrabold">{data.student.full_name}</h2>
            <p className="text-xs text-slate-300 mt-0.5">
              الرقم: {data.student.student_code} • {data.student.academic_unit_name} • {data.institution_name}
            </p>
          </div>
        </div>
        <div className="bg-white/10 px-4 py-2 rounded-xl text-center">
          <div className="text-xl font-extrabold">{data.results.filter((r) => r.is_graded).length}</div>
          <div className="text-[11px] text-slate-300">اختبارات مصحّحة</div>
        </div>
      </div>

      {data.results.length === 0 ? (
        <div className="bg-white border border-dashed border-slate-300 rounded-2xl p-10 text-center text-slate-500">
          لا توجد نتائج اختبارات منشورة لهذا الطالب حتى الآن.
        </div>
      ) : (
        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
          {data.results.map((r) => (
            <div key={r.exam_id} className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
              <div className="flex items-start justify-between gap-3">
                <div>
                  <h3 className="font-extrabold text-lg text-[#1B365D]">{r.exam_title}</h3>
                  <div className="text-xs text-slate-500 mt-0.5">
                    {r.subject_name} • {r.exam_date} • نموذج ({r.version_label_ar})
                  </div>
                </div>
                {r.is_graded ? (
                  <div className="bg-teal-600 text-white px-3.5 py-2 rounded-xl text-center min-w-24">
                    <div className="font-extrabold text-lg">
                      {r.total_score} / {r.total_marks}
                    </div>
                    <div className="text-[11px] text-teal-100 font-bold">{r.percentage}%</div>
                  </div>
                ) : (
                  <span className="inline-flex items-center gap-1 px-3 py-1 rounded-full bg-slate-100 text-slate-600 text-xs font-bold">
                    <Clock className="w-3.5 h-3.5" />
                    بانتظار التصحيح
                  </span>
                )}
              </div>

              {r.is_graded && (
                <div className="grid grid-cols-2 gap-2.5 text-xs">
                  <div className="p-3 rounded-xl bg-blue-50 border border-blue-200">
                    <div className="text-blue-700 font-bold">الفقرة 1 (صح / خطأ)</div>
                    <div className="text-base font-extrabold text-[#1B365D] mt-0.5">
                      {r.section1_earned} / {r.section1_total}
                    </div>
                  </div>
                  <div className="p-3 rounded-xl bg-indigo-50 border border-indigo-200">
                    <div className="text-indigo-700 font-bold">الفقرة 2 (اختيار 1-4)</div>
                    <div className="text-base font-extrabold text-[#1B365D] mt-0.5">
                      {r.section2_earned} / {r.section2_total}
                    </div>
                  </div>
                </div>
              )}

              {r.is_graded && (
                <div className="flex items-center justify-between text-xs text-slate-600 pt-2 border-t border-slate-100">
                  <span className="inline-flex items-center gap-1 text-emerald-700 font-bold">
                    <CheckCircle2 className="w-4 h-4" />
                    إجابات صحيحة: {r.correct_cnt}
                  </span>
                  <span className="inline-flex items-center gap-1 text-slate-500 font-semibold">
                    <Award className="w-4 h-4 text-amber-500" />
                    أخطاء: {r.wrong_cnt}
                  </span>
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
};
