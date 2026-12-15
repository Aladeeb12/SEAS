import React, { useEffect, useState } from 'react';
import { Printer, QrCode, FileText, KeyRound, Trash2, BarChart3, Download, CheckCircle2 } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { Exam } from '../types';
import { WorkflowStepper } from '../components/WorkflowStepper';
import { NavPage } from '../components/Layout';
import { Modal } from '../components/Modal';

const OPT_AR: Record<string, string> = { '1': '1', '2': '2', '3': '3', '4': '4', A: '1', B: '2', C: '3', D: '4', T: 'ص', F: 'خ' };

interface ExamsListPageProps {
  highlightExamId?: string | null;
  onOpenReport: (examId: string) => void;
  onNavigate: (page: NavPage) => void;
}

export const ExamsListPage: React.FC<ExamsListPageProps> = ({
  highlightExamId,
  onOpenReport,
  onNavigate,
}) => {
  const [exams, setExams] = useState<Exam[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [keyModalExam, setKeyModalExam] = useState<Exam | null>(null);
  const [busyMsg, setBusyMsg] = useState('');

  const loadExams = async () => {
    setLoading(true);
    try {
      const data = await apiFetch<Exam[]>('/api/exams');
      setExams(data);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تحميل الاختبارات');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadExams();
  }, []);

  const handleDownload = async (url: string, filename: string, openInTab = true) => {
    setBusyMsg('جاري تجهيز ملف PDF عالي الدقة...');
    setError('');
    try {
      await downloadProtectedFile(url, filename, openInTab);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر توليد ملف PDF');
    } finally {
      setBusyMsg('');
    }
  };

  const handleDelete = async (id: string) => {
    if (!confirm('هل تريد حذف هذا الاختبار بجميع نماذجه وأوراق الإجابة؟')) return;
    await apiFetch(`/api/exams/${id}`, { method: 'DELETE' });
    await loadExams();
  };

  return (
    <div className="space-y-5">
      <WorkflowStepper
        activeStep={2}
        onSelectStep={(step) => {
          if (step === 1) onNavigate('create-exam');
          if (step === 3) onNavigate('omr-scanner');
        }}
      />

      <div className="flex items-center justify-between flex-wrap gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">الاختبارات وطباعة أوراق الأسئلة والإجابة (PDF + QR)</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            اطبع أوراق الأسئلة لكل نموذج (أ، ب، ج، د) وأوراق التظليل الموحدة A4 المزودة بعلامات الزوايا الأربع ورمز QR لكل طالب.
          </p>
        </div>
        <button
          type="button"
          onClick={() => onNavigate('create-exam')}
          className="px-4 py-2.5 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer"
        >
          + إنشاء اختبار جديد
        </button>
      </div>

      {busyMsg && (
        <div className="p-3 rounded-xl bg-blue-50 border border-blue-200 text-blue-800 text-sm font-bold">
          {busyMsg}
        </div>
      )}
      {error && (
        <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">
          {error}
        </div>
      )}

      {loading ? (
        <div className="bg-white rounded-2xl p-10 text-center text-slate-500 border border-slate-200">
          جاري التحميل...
        </div>
      ) : exams.length === 0 ? (
        <div className="bg-white rounded-2xl p-12 text-center border border-dashed border-slate-300 space-y-3">
          <p className="text-slate-600 font-bold">لا توجد اختبارات مولّدة بعد.</p>
          <button
            type="button"
            onClick={() => onNavigate('create-exam')}
            className="px-5 py-2.5 rounded-xl bg-teal-600 text-white text-sm font-bold cursor-pointer"
          >
            ابدأ بإنشاء أول اختبار
          </button>
        </div>
      ) : (
        <div className="space-y-4">
          {exams.map((exam) => {
            const isHighlighted = highlightExamId === exam.id;
            return (
              <div
                key={exam.id}
                className={`bg-white rounded-2xl p-5 border shadow-xs transition space-y-4 ${
                  isHighlighted ? 'border-teal-500 ring-2 ring-teal-500/20' : 'border-slate-200'
                }`}
              >
                <div className="flex flex-col md:flex-row md:items-start justify-between gap-3">
                  <div>
                    <div className="flex flex-wrap items-center gap-2">
                      {isHighlighted && (
                        <span className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full bg-emerald-100 text-emerald-800 text-xs font-bold">
                          <CheckCircle2 className="w-3.5 h-3.5" />
                          تم التوليد بنجاح
                        </span>
                      )}
                      <h3 className="text-lg font-extrabold text-[#1B365D]">{exam.title}</h3>
                    </div>
                    <div className="text-xs text-slate-500 mt-1 flex flex-wrap gap-x-3 gap-y-1">
                      <span>المادة: <strong>{exam.subject_name}</strong></span>
                      <span>الوحدة: <strong>{exam.academic_unit_name}</strong></span>
                      <span>التاريخ: <strong>{exam.exam_date}</strong></span>
                      <span>الأسئلة: <strong>{exam.question_count}</strong></span>
                      <span>التوزيع: <strong>{exam.grading_mode === 'AUTO' ? 'تلقائي للفقرات' : 'يدوي'}</strong> (ف1: {exam.section1_total_marks} / ف2: {exam.section2_total_marks})</span>
                      <span>الدرجة الكلية: <strong>{exam.total_marks}</strong></span>
                      <span>أوراق الطلاب: <strong>{exam.student_count}</strong></span>
                    </div>
                  </div>

                  <div className="flex flex-wrap items-center gap-2">
                    <button
                      type="button"
                      onClick={() =>
                        handleDownload(
                          `/api/exams/${exam.id}/bubble-sheets/pdf`,
                          `seas_bubble_sheets_${exam.id.slice(0, 8)}.pdf`,
                          true
                        )
                      }
                      className="inline-flex items-center gap-1.5 px-4 py-2 rounded-xl bg-teal-600 hover:bg-teal-700 text-white text-sm font-bold shadow-xs cursor-pointer"
                    >
                      <QrCode className="w-4 h-4" />
                      <span>طباعة أوراق الإجابة (Bubble Sheets + QR)</span>
                    </button>
                    <button
                      type="button"
                      onClick={() => setKeyModalExam(exam)}
                      className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-sm font-bold cursor-pointer"
                    >
                      <KeyRound className="w-4 h-4" />
                      <span>مفاتيح الإجابة</span>
                    </button>
                    <button
                      type="button"
                      onClick={() => onOpenReport(exam.id)}
                      className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-indigo-50 hover:bg-indigo-100 text-indigo-800 border border-indigo-200 text-sm font-bold cursor-pointer"
                    >
                      <BarChart3 className="w-4 h-4" />
                      <span>التقارير</span>
                    </button>
                    <button
                      type="button"
                      onClick={() => handleDelete(exam.id)}
                      className="p-2 rounded-xl text-slate-400 hover:text-rose-600 hover:bg-rose-50 cursor-pointer"
                      title="حذف الاختبار"
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                </div>

                {/* Versions Print Bar */}
                <div className="bg-slate-50 border border-slate-200 rounded-xl p-3.5">
                  <div className="text-xs font-bold text-slate-600 mb-2.5 flex items-center justify-between flex-wrap gap-2">
                    <span>نماذج أوراق الأسئلة المولّدة عشوائياً (اضغط للفتح والطباعة PDF):</span>
                    <button
                      type="button"
                      onClick={() =>
                        handleDownload(
                          `/api/exams/${exam.id}/bundle`,
                          `seas_offline_bundle_${exam.id.slice(0, 8)}.json`,
                          false
                        )
                      }
                      className="inline-flex items-center gap-1 text-teal-700 hover:underline cursor-pointer"
                    >
                      <Download className="w-3.5 h-3.5" />
                      <span>تصدير حزمة الهاتف Offline (JSON)</span>
                    </button>
                  </div>

                  <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-2.5">
                    {exam.versions.map((v) => (
                      <div
                        key={v.id}
                        className="bg-white border border-slate-200 rounded-xl p-3 flex flex-col justify-between gap-2"
                      >
                        <div className="flex items-center justify-between">
                          <span className="font-extrabold text-[#1B365D]">نموذج ({v.version_label_ar})</span>
                          <span className="text-xs bg-slate-100 px-2 py-0.5 rounded-full font-bold text-slate-600">
                            {v.sheet_count} طالب
                          </span>
                        </div>
                        <div className="flex gap-1.5">
                          <button
                            type="button"
                            onClick={() =>
                              handleDownload(
                                `/api/exams/${exam.id}/versions/${v.version_code}/pdf`,
                                `exam_${v.version_code}_questions.pdf`,
                                true
                              )
                            }
                            className="flex-1 inline-flex items-center justify-center gap-1 px-2.5 py-1.5 rounded-lg bg-[#1B365D] hover:bg-[#142a4a] text-white text-xs font-bold cursor-pointer"
                          >
                            <FileText className="w-3.5 h-3.5" />
                            <span>الأسئلة PDF</span>
                          </button>
                          <button
                            type="button"
                            onClick={() =>
                              handleDownload(
                                `/api/exams/${exam.id}/versions/${v.version_code}/pdf?include_key=true`,
                                `exam_${v.version_code}_answer_key.pdf`,
                                true
                              )
                            }
                            className="inline-flex items-center justify-center gap-1 px-2.5 py-1.5 rounded-lg border border-slate-300 hover:bg-slate-100 text-slate-700 text-xs font-bold cursor-pointer"
                            title="ورقة الأسئلة مع الإجابات الصحيحة"
                          >
                            <Printer className="w-3.5 h-3.5" />
                            <span>المفتاح</span>
                          </button>
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              </div>
            );
          })}
        </div>
      )}

      {/* Answer Keys Modal */}
      <Modal
        open={Boolean(keyModalExam)}
        title={`مفاتيح الإجابة المولّدة — ${keyModalExam?.title || ''}`}
        onClose={() => setKeyModalExam(null)}
        maxWidthClass="max-w-3xl"
      >
        {keyModalExam && (
          <div className="space-y-4">
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
              {keyModalExam.versions.map((v) => (
                <div key={v.id} className="border border-slate-200 rounded-xl overflow-hidden">
                  <div className="bg-[#1B365D] text-white px-4 py-2 font-bold text-sm flex justify-between">
                    <span>نموذج ({v.version_label_ar})</span>
                    <span>{v.question_count} سؤال</span>
                  </div>
                  <div className="p-3 grid grid-cols-4 gap-2 text-xs">
                    {Object.entries(v.answer_key).map(([qNo, info]) => (
                      <div
                        key={qNo}
                        className="flex items-center justify-between px-2.5 py-1.5 rounded-lg bg-slate-50 border border-slate-200"
                      >
                        <span className="font-bold text-slate-500">س{qNo}</span>
                        <span className="font-extrabold text-emerald-700">
                          {OPT_AR[info.correct] || info.correct}
                        </span>
                      </div>
                    ))}
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}
      </Modal>
    </div>
  );
};
