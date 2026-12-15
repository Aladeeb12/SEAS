import React, { useEffect, useState } from 'react';
import { Download, FileSpreadsheet, FileText, Sparkles, AlertTriangle, CheckCircle2 } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { Exam, ExamReport } from '../types';
import { WorkflowStepper } from '../components/WorkflowStepper';
import { NavPage } from '../components/Layout';

interface ReportsPageProps {
  initialExamId?: string | null;
  onNavigate: (page: NavPage) => void;
}

export const ReportsPage: React.FC<ReportsPageProps> = ({ initialExamId, onNavigate }) => {
  const [exams, setExams] = useState<Exam[]>([]);
  const [selectedExamId, setSelectedExamId] = useState(initialExamId || '');
  const [report, setReport] = useState<ExamReport | null>(null);
  const [loading, setLoading] = useState(false);
  const [simulating, setSimulating] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    apiFetch<Exam[]>('/api/exams').then((list) => {
      setExams(list);
      if (initialExamId) {
        setSelectedExamId(initialExamId);
      } else if (list.length > 0 && !selectedExamId) {
        setSelectedExamId(list[0].id);
      }
    });
  }, [initialExamId]);

  const loadReport = async (id: string) => {
    if (!id) return;
    setLoading(true);
    setError('');
    try {
      const data = await apiFetch<ExamReport>(`/api/reports/exams/${id}`);
      setReport(data);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تحميل التقرير');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (selectedExamId) loadReport(selectedExamId);
  }, [selectedExamId]);

  const handleSimulate = async () => {
    if (!selectedExamId) return;
    setSimulating(true);
    setError('');
    try {
      await apiFetch(`/api/reports/exams/${selectedExamId}/simulate-grading`, { method: 'POST' });
      await loadReport(selectedExamId);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذرت المحاكاة');
    } finally {
      setSimulating(false);
    }
  };

  return (
    <div className="space-y-5">
      <WorkflowStepper
        activeStep={3}
        onSelectStep={(step) => {
          if (step === 1) onNavigate('create-exam');
          if (step === 2) onNavigate('exams');
        }}
      />

      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">كشوف الدرجات وتحليل صعوبة الأسئلة</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            تصدير فوري بصيغتي Excel و PDF، وحساب تلقائي لنسبة الإجابات الصحيحة لكل سؤال وتوزيع الدرجات.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <select
            value={selectedExamId}
            onChange={(e) => setSelectedExamId(e.target.value)}
            className="px-3.5 py-2 rounded-xl border border-slate-300 bg-white text-sm font-semibold min-w-56"
          >
            <option value="">اختر اختباراً...</option>
            {exams.map((ex) => (
              <option key={ex.id} value={ex.id}>
                {ex.title} ({ex.academic_unit_name})
              </option>
            ))}
          </select>

          {selectedExamId && (
            <>
              <button
                type="button"
                onClick={handleSimulate}
                disabled={simulating}
                className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-amber-500 hover:bg-amber-600 text-white text-sm font-bold cursor-pointer"
                title="معاينة بيانات تصحيح تجريبية لاختبار التقارير قبل المرحلة 2"
              >
                <Sparkles className="w-4 h-4" />
                <span>{simulating ? 'جاري المحاكاة...' : 'محاكاة تصحيح (للمعاينة)'}</span>
              </button>
              <button
                type="button"
                onClick={() =>
                  downloadProtectedFile(
                    `/api/reports/exams/${selectedExamId}/export/excel`,
                    `seas_grades_${selectedExamId.slice(0, 8)}.xlsx`,
                    false
                  )
                }
                className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-bold cursor-pointer"
              >
                <FileSpreadsheet className="w-4 h-4" />
                <span>تصدير Excel</span>
              </button>
              <button
                type="button"
                onClick={() =>
                  downloadProtectedFile(
                    `/api/reports/exams/${selectedExamId}/export/pdf`,
                    `seas_grades_${selectedExamId.slice(0, 8)}.pdf`,
                    true
                  )
                }
                className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-bold cursor-pointer"
              >
                <FileText className="w-4 h-4" />
                <span>طباعة PDF</span>
              </button>
            </>
          )}
        </div>
      </div>

      {error && <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      {!selectedExamId ? (
        <div className="bg-white border border-dashed border-slate-300 rounded-2xl p-10 text-center text-slate-500">
          أنشئ اختباراً أولاً لاستعراض كشف الدرجات وتحليل صعوبة الأسئلة.
        </div>
      ) : loading || !report ? (
        <div className="bg-white border border-slate-200 rounded-2xl p-10 text-center text-slate-500">
          جاري تحميل التقرير...
        </div>
      ) : (
        <div className="space-y-6">
          {/* Summary metrics */}
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
            <div className="bg-white border border-slate-200 rounded-2xl p-4">
              <div className="text-xs text-slate-500 font-bold">الأوراق المصحّحة</div>
              <div className="text-2xl font-extrabold text-[#1B365D] mt-1">
                {report.graded_students} / {report.total_students}
              </div>
            </div>
            <div className="bg-white border border-slate-200 rounded-2xl p-4">
              <div className="text-xs text-slate-500 font-bold">متوسط النسبة المئوية</div>
              <div className="text-2xl font-extrabold text-teal-700 mt-1">{report.average_percentage}%</div>
            </div>
            <div className="bg-white border border-slate-200 rounded-2xl p-4">
              <div className="text-xs text-slate-500 font-bold">أعلى درجة</div>
              <div className="text-2xl font-extrabold text-emerald-700 mt-1">
                {report.highest_score} / {report.total_marks}
              </div>
            </div>
            <div className="bg-white border border-slate-200 rounded-2xl p-4">
              <div className="text-xs text-slate-500 font-bold">أدنى درجة</div>
              <div className="text-2xl font-extrabold text-amber-700 mt-1">
                {report.lowest_score} / {report.total_marks}
              </div>
            </div>
          </div>

          {/* Distribution Bars */}
          <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs">
            <h3 className="font-bold text-[#1B365D] mb-4">توزيع درجات الطلاب</h3>
            <div className="space-y-3">
              {report.score_distribution.map((b) => {
                const maxVal = Math.max(1, report.graded_students);
                const widthPct = Math.round((b.count / maxVal) * 100);
                return (
                  <div key={b.label} className="flex items-center gap-3 text-sm">
                    <div className="w-40 text-xs font-bold text-slate-700 shrink-0">{b.label}</div>
                    <div className="flex-1 h-6 bg-slate-100 rounded-full overflow-hidden">
                      <div
                        className="h-full bg-teal-600 rounded-full transition-all"
                        style={{ width: `${widthPct}%` }}
                      />
                    </div>
                    <div className="w-16 text-left font-bold text-slate-700 text-xs">{b.count} طالب</div>
                  </div>
                );
              })}
            </div>
          </div>

          {/* Grade Table */}
          <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
            <div className="px-5 py-3.5 border-b border-slate-200 flex items-center justify-between">
              <h3 className="font-bold text-[#1B365D]">كشف الدرجات التفصيلي ({report.grades.length} طالب)</h3>
              <Download className="w-4 h-4 text-slate-400" />
            </div>
            <div className="overflow-x-auto">
              <table className="w-full text-sm text-right">
                <thead className="bg-[#1B365D] text-white">
                  <tr>
                    <th className="px-4 py-2.5">الرقم</th>
                    <th className="px-4 py-2.5">اسم الطالب</th>
                    <th className="px-4 py-2.5 text-center">النموذج</th>
                    <th className="px-4 py-2.5 text-center">الدرجة</th>
                    <th className="px-4 py-2.5 text-center">النسبة</th>
                    <th className="px-4 py-2.5 text-center">صحيحة / خاطئة</th>
                    <th className="px-4 py-2.5 text-center">الحالة</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100">
                  {report.grades.map((g) => (
                    <tr key={g.sheet_id} className="hover:bg-slate-50">
                      <td className="px-4 py-2.5 font-mono text-xs font-bold">{g.student_code}</td>
                      <td className="px-4 py-2.5 font-semibold text-slate-800">{g.student_name}</td>
                      <td className="px-4 py-2.5 text-center font-bold">{g.version_label_ar}</td>
                      <td className="px-4 py-2.5 text-center font-extrabold text-[#1B365D]">
                        {g.is_graded ? `${g.total_score} / ${g.total_marks}` : '-'}
                      </td>
                      <td className="px-4 py-2.5 text-center font-bold">
                        {g.is_graded ? `${g.percentage}%` : '-'}
                      </td>
                      <td className="px-4 py-2.5 text-center text-xs">
                        {g.is_graded ? `${g.correct_cnt} ✓ / ${g.wrong_cnt} ✗` : '-'}
                      </td>
                      <td className="px-4 py-2.5 text-center">
                        {g.requires_review ? (
                          <span className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full bg-amber-100 text-amber-800 text-xs font-bold">
                            <AlertTriangle className="w-3.5 h-3.5" />
                            مراجعة (مزدوج/فارغ)
                          </span>
                        ) : g.is_graded ? (
                          <span className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full bg-emerald-100 text-emerald-800 text-xs font-bold">
                            <CheckCircle2 className="w-3.5 h-3.5" />
                            مُصحّح
                          </span>
                        ) : (
                          <span className="px-2.5 py-0.5 rounded-full bg-slate-100 text-slate-600 text-xs font-semibold">
                            بانتظار المسح (المرحلة 2)
                          </span>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          {/* Question Difficulty Analysis (FR-17) */}
          <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
            <div className="px-5 py-3.5 border-b border-slate-200">
              <h3 className="font-bold text-[#1B365D]">تحليل مستوى صعوبة الأسئلة (معامل السهولة عبر جميع النماذج)</h3>
            </div>
            <div className="overflow-x-auto">
              <table className="w-full text-sm text-right">
                <thead className="bg-slate-100 text-slate-700">
                  <tr>
                    <th className="px-4 py-2.5 w-12">#</th>
                    <th className="px-4 py-2.5">نص السؤال</th>
                    <th className="px-4 py-2.5 text-center w-28">المحاولات</th>
                    <th className="px-4 py-2.5 text-center w-36">نسبة الإجابات الصحيحة</th>
                    <th className="px-4 py-2.5 text-center w-28">التصنيف</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100">
                  {report.difficulty_analysis.map((item) => (
                    <tr key={item.question_id} className="hover:bg-slate-50">
                      <td className="px-4 py-2.5 font-bold text-slate-500">{item.index}</td>
                      <td className="px-4 py-2.5 font-medium text-slate-800">{item.stem_text}</td>
                      <td className="px-4 py-2.5 text-center">{item.attempts}</td>
                      <td className="px-4 py-2.5">
                        <div className="flex items-center gap-2">
                          <div className="flex-1 h-2.5 bg-slate-100 rounded-full overflow-hidden">
                            <div
                              className={`h-full rounded-full ${
                                item.correct_rate >= 80
                                  ? 'bg-emerald-500'
                                  : item.correct_rate >= 45
                                  ? 'bg-amber-500'
                                  : 'bg-rose-500'
                              }`}
                              style={{ width: `${item.correct_rate}%` }}
                            />
                          </div>
                          <span className="text-xs font-bold w-11 text-left">{item.correct_rate}%</span>
                        </div>
                      </td>
                      <td className="px-4 py-2.5 text-center">
                        <span
                          className={`px-2.5 py-0.5 rounded-full text-xs font-bold ${
                            item.difficulty_label === 'سهل'
                              ? 'bg-emerald-50 text-emerald-700'
                              : item.difficulty_label === 'متوسط'
                              ? 'bg-amber-50 text-amber-700'
                              : item.difficulty_label === 'صعب'
                              ? 'bg-rose-50 text-rose-700'
                              : 'bg-slate-100 text-slate-500'
                          }`}
                        >
                          {item.difficulty_label}
                        </span>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};
