import React, { useEffect, useState } from 'react';
import { Shuffle, Sparkles, CheckSquare, Square, Printer, Calculator } from 'lucide-react';
import { apiFetch } from '../api/client';
import { AcademicUnit, Exam, GradingMode, Question, Subject } from '../types';
import { WorkflowStepper } from '../components/WorkflowStepper';
import { NavPage } from '../components/Layout';

const CHOICE_AR: Record<string, string> = { '1': '1', '2': '2', '3': '3', '4': '4', T: 'صح', F: 'خطأ' };

interface ExamWizardPageProps {
  onExamCreated: (exam: Exam) => void;
  onNavigate: (page: NavPage) => void;
}

/**
 * 2-Section Structured Exam Creator with AUTO (Equal Section Split) & MANUAL Grading Modes (Req 5).
 */
export const ExamWizardPage: React.FC<ExamWizardPageProps> = ({ onExamCreated, onNavigate }) => {
  const [units, setUnits] = useState<AcademicUnit[]>([]);
  const [subjects, setSubjects] = useState<Subject[]>([]);
  const [questions, setQuestions] = useState<Question[]>([]);

  const [title, setTitle] = useState('اختبار الشهر الأول');
  const [subjectId, setSubjectId] = useState('');
  const [unitId, setUnitId] = useState('');
  const [examDate, setExamDate] = useState(() => new Date().toISOString().slice(0, 10));
  const [versionCount, setVersionCount] = useState(3);
  const [shuffleQuestions, setShuffleQuestions] = useState(true);
  const [shuffleOptions, setShuffleOptions] = useState(true);

  // Grading mode: AUTO (section totals divided equally) | MANUAL (custom mark per question)
  const [gradingMode, setGradingMode] = useState<GradingMode>('AUTO');
  const [sec1TotalMarks, setSec1TotalMarks] = useState(10);
  const [sec2TotalMarks, setSec2TotalMarks] = useState(20);

  const [selectionMode, setSelectionMode] = useState<'MANUAL' | 'RANDOM'>('MANUAL');
  const [selectedIds, setSelectedIds] = useState<Record<string, number>>({});
  const [randomTfCount, setRandomTfCount] = useState(4);
  const [randomMcqCount, setRandomMcqCount] = useState(6);

  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    Promise.all([
      apiFetch<AcademicUnit[]>('/api/academic-units?assigned_only=true'),
      apiFetch<Subject[]>('/api/subjects?assigned_only=true'),
    ]).then(([u, s]) => {
      setUnits(u);
      setSubjects(s);
      const leafWithStudents = u.find((x) => x.student_count > 0) || u[0];
      if (leafWithStudents) setUnitId(leafWithStudents.id);
      const subjWithQs = s.find((x) => x.question_count > 0) || s[0];
      if (subjWithQs) setSubjectId(subjWithQs.id);
    });
  }, []);

  useEffect(() => {
    if (!subjectId) return;
    apiFetch<Question[]>(`/api/questions?subject_id=${subjectId}`).then((qs) => {
      setQuestions(qs);
      const initial: Record<string, number> = {};
      qs.forEach((q) => {
        initial[q.id] = q.default_weight;
      });
      setSelectedIds(initial);
      const tfPool = qs.filter((q) => q.question_type === 'TRUE_FALSE').length;
      const mcqPool = qs.filter((q) => q.question_type === 'MCQ').length;
      setRandomTfCount(Math.min(5, tfPool));
      setRandomMcqCount(Math.min(8, mcqPool));
    });
  }, [subjectId]);

  const tfQuestions = questions.filter((q) => q.question_type === 'TRUE_FALSE');
  const mcqQuestions = questions.filter((q) => q.question_type === 'MCQ');

  const selectedTfCount =
    selectionMode === 'MANUAL'
      ? tfQuestions.filter((q) => selectedIds[q.id] !== undefined).length
      : randomTfCount;
  const selectedMcqCount =
    selectionMode === 'MANUAL'
      ? mcqQuestions.filter((q) => selectedIds[q.id] !== undefined).length
      : randomMcqCount;

  const autoTfPerQ = selectedTfCount > 0 ? (sec1TotalMarks / selectedTfCount).toFixed(2) : '0';
  const autoMcqPerQ = selectedMcqCount > 0 ? (sec2TotalMarks / selectedMcqCount).toFixed(2) : '0';

  const manualTotal = Object.values(selectedIds).reduce((a, b) => a + b, 0);
  const effectiveTotalMarks =
    gradingMode === 'AUTO'
      ? (selectedTfCount > 0 ? sec1TotalMarks : 0) + (selectedMcqCount > 0 ? sec2TotalMarks : 0)
      : manualTotal;

  const toggleQuestion = (q: Question) => {
    setSelectedIds((prev) => {
      const copy = { ...prev };
      if (copy[q.id] !== undefined) delete copy[q.id];
      else copy[q.id] = q.default_weight;
      return copy;
    });
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setSubmitting(true);
    try {
      const payload = {
        title,
        subject_id: subjectId,
        academic_unit_id: unitId,
        exam_date: examDate,
        version_count: versionCount,
        shuffle_questions: shuffleQuestions,
        shuffle_options: shuffleOptions,
        grading_mode: gradingMode,
        section1_total_marks: gradingMode === 'AUTO' ? sec1TotalMarks : 0,
        section2_total_marks: gradingMode === 'AUTO' ? sec2TotalMarks : 0,
        selection_mode: selectionMode,
        selected_questions:
          selectionMode === 'MANUAL'
            ? Object.entries(selectedIds).map(([question_id, marks]) => ({ question_id, marks }))
            : [],
        random_tf_count: selectionMode === 'RANDOM' ? randomTfCount : 0,
        random_mcq_count: selectionMode === 'RANDOM' ? randomMcqCount : 0,
      };
      const created = await apiFetch<Exam>('/api/exams', {
        method: 'POST',
        body: JSON.stringify(payload),
      });
      onExamCreated(created);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إنشاء الاختبار');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="space-y-5">
      <WorkflowStepper
        activeStep={1}
        onSelectStep={(step) => {
          if (step === 2) onNavigate('exams');
          if (step === 3) onNavigate('omr-scanner');
        }}
      />

      {error && <div className="p-3.5 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      <form onSubmit={handleSubmit} className="space-y-5">
        {/* Basic Exam Info */}
        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex items-center justify-between flex-wrap gap-2">
            <div>
              <h2 className="text-xl font-extrabold text-[#1B365D]">إنشاء اختبار منظم بفقرتين (صح/خطأ + اختيار 1-4)</h2>
              <p className="text-xs text-slate-500 mt-0.5">
                الفقرة الأولى: أسئلة صح أو خطأ — الفقرة الثانية: أسئلة اختيار من متعدد (1، 2، 3، 4).
              </p>
            </div>
            <div className="flex items-center gap-2 text-xs font-bold bg-teal-50 text-teal-800 px-3.5 py-2 rounded-xl border border-teal-200">
              <Shuffle className="w-4 h-4" />
              <span>
                الفقرة 1: {selectedTfCount} | الفقرة 2: {selectedMcqCount} | المجموع: {effectiveTotalMarks} درجة
              </span>
            </div>
          </div>

          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
            <div className="lg:col-span-2">
              <label className="block text-xs font-bold text-slate-600 mb-1">عنوان الاختبار</label>
              <input type="text" value={title} onChange={(e) => setTitle(e.target.value)} required className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm" />
            </div>
            <div>
              <label className="block text-xs font-bold text-slate-600 mb-1">المادة الدراسية</label>
              <select value={subjectId} onChange={(e) => setSubjectId(e.target.value)} required className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm bg-white">
                {subjects.map((s) => (
                  <option key={s.id} value={s.id}>{s.name} ({s.question_count})</option>
                ))}
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold text-slate-600 mb-1">الشعبة / المجموعة</label>
              <select value={unitId} onChange={(e) => setUnitId(e.target.value)} required className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm bg-white">
                {units.map((u) => (
                  <option key={u.id} value={u.id}>{u.name} ({u.student_count} طالب)</option>
                ))}
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold text-slate-600 mb-1">تاريخ الاختبار</label>
              <input type="date" value={examDate} onChange={(e) => setExamDate(e.target.value)} required className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm" />
            </div>
            <div>
              <label className="block text-xs font-bold text-slate-600 mb-1">عدد النماذج لمنع الغش</label>
              <select value={versionCount} onChange={(e) => setVersionCount(Number(e.target.value))} className="w-full px-3.5 py-2.5 rounded-xl border border-teal-400 bg-teal-50/50 text-teal-900 font-bold text-sm">
                <option value={1}>نموذج واحد (أ)</option>
                <option value={2}>نموذجان (أ، ب)</option>
                <option value={3}>3 نماذج (أ، ب، ج)</option>
                <option value={4}>4 نماذج (أ، ب، ج، د)</option>
              </select>
            </div>
            <div className="lg:col-span-2 flex flex-wrap items-center gap-5 pt-4">
              <label className="inline-flex items-center gap-2 text-sm font-semibold text-slate-700 cursor-pointer">
                <input type="checkbox" checked={shuffleQuestions} onChange={(e) => setShuffleQuestions(e.target.checked)} className="w-4 h-4 accent-[#1B365D]" />
                <span>خلط الأسئلة داخل كل فقرة</span>
              </label>
              <label className="inline-flex items-center gap-2 text-sm font-semibold text-slate-700 cursor-pointer">
                <input type="checkbox" checked={shuffleOptions} onChange={(e) => setShuffleOptions(e.target.checked)} className="w-4 h-4 accent-[#1B365D]" />
                <span>خلط الخيارات (1، 2، 3، 4)</span>
              </label>
            </div>
          </div>
        </div>

        {/* Grading Mode Panel (AUTO vs MANUAL — Req 5) */}
        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex items-center justify-between flex-wrap gap-3">
            <div className="flex items-center gap-2 font-extrabold text-[#1B365D]">
              <Calculator className="w-5 h-5 text-teal-600" />
              <span>آلية توزيع الدرجات</span>
            </div>
            <div className="flex gap-2 bg-slate-100 p-1 rounded-xl">
              <button
                type="button"
                onClick={() => setGradingMode('AUTO')}
                className={`px-4 py-1.5 rounded-lg text-xs font-bold cursor-pointer ${
                  gradingMode === 'AUTO' ? 'bg-[#1B365D] text-white' : 'text-slate-600'
                }`}
              >
                توزيع تلقائي (حسب مجموع كل فقرة)
              </button>
              <button
                type="button"
                onClick={() => {
                  setGradingMode('MANUAL');
                  setSelectionMode('MANUAL');
                }}
                className={`px-4 py-1.5 rounded-lg text-xs font-bold cursor-pointer ${
                  gradingMode === 'MANUAL' ? 'bg-teal-600 text-white' : 'text-slate-600'
                }`}
              >
                توزيع يدوي (درجة مخصصة لكل سؤال)
              </button>
            </div>
          </div>

          {gradingMode === 'AUTO' ? (
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
              <div className="p-4 rounded-xl bg-emerald-50/70 border border-emerald-200 flex items-center justify-between gap-4">
                <div>
                  <div className="font-bold text-emerald-900">مجموع درجات الفقرة الأولى (صح أو خطأ)</div>
                  <div className="text-xs text-emerald-700 mt-0.5">
                    {selectedTfCount} سؤال ← <strong>{autoTfPerQ}</strong> درجة لكل سؤال تلقائياً
                  </div>
                </div>
                <input
                  type="number"
                  min={0}
                  step="0.5"
                  value={sec1TotalMarks}
                  onChange={(e) => setSec1TotalMarks(parseFloat(e.target.value) || 0)}
                  className="w-24 text-center font-extrabold text-lg px-2 py-2 rounded-xl border border-emerald-400 bg-white"
                />
              </div>
              <div className="p-4 rounded-xl bg-blue-50/70 border border-blue-200 flex items-center justify-between gap-4">
                <div>
                  <div className="font-bold text-blue-900">مجموع درجات الفقرة الثانية (اختيار 1-4)</div>
                  <div className="text-xs text-blue-700 mt-0.5">
                    {selectedMcqCount} سؤال ← <strong>{autoMcqPerQ}</strong> درجة لكل سؤال تلقائياً
                  </div>
                </div>
                <input
                  type="number"
                  min={0}
                  step="0.5"
                  value={sec2TotalMarks}
                  onChange={(e) => setSec2TotalMarks(parseFloat(e.target.value) || 0)}
                  className="w-24 text-center font-extrabold text-lg px-2 py-2 rounded-xl border border-blue-400 bg-white"
                />
              </div>
            </div>
          ) : (
            <div className="p-3.5 rounded-xl bg-amber-50 border border-amber-200 text-xs text-amber-900 font-semibold">
              الوضع اليدوي مفعّل: يمكنك تعديل درجة كل سؤال بشكل فردي من الجدول أدناه. المجموع الحالي: <strong>{manualTotal}</strong> درجة.
            </div>
          )}
        </div>

        {/* Question Selection Panel */}
        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="flex gap-2">
              <button
                type="button"
                onClick={() => setSelectionMode('MANUAL')}
                className={`px-4 py-2 rounded-xl text-sm font-bold cursor-pointer ${
                  selectionMode === 'MANUAL' ? 'bg-[#1B365D] text-white' : 'bg-slate-100 text-slate-700'
                }`}
              >
                اختيار الأسئلة من البنك ({questions.length})
              </button>
              {gradingMode === 'AUTO' && (
                <button
                  type="button"
                  onClick={() => setSelectionMode('RANDOM')}
                  className={`inline-flex items-center gap-1.5 px-4 py-2 rounded-xl text-sm font-bold cursor-pointer ${
                    selectionMode === 'RANDOM' ? 'bg-teal-600 text-white' : 'bg-slate-100 text-slate-700'
                  }`}
                >
                  <Sparkles className="w-4 h-4" />
                  <span>سحب عشوائي لكل فقرة</span>
                </button>
              )}
            </div>
          </div>

          {selectionMode === 'RANDOM' ? (
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
              <div className="p-4 rounded-xl bg-slate-50 border border-slate-200 flex items-center justify-between">
                <div>
                  <div className="font-bold text-slate-800">عدد أسئلة الفقرة الأولى (صح أو خطأ)</div>
                  <div className="text-xs text-slate-500">المتوفر في البنك: {tfQuestions.length}</div>
                </div>
                <input
                  type="number"
                  min={0}
                  max={tfQuestions.length}
                  value={randomTfCount}
                  onChange={(e) => setRandomTfCount(Number(e.target.value))}
                  className="w-24 text-center font-bold text-lg px-2 py-2 rounded-xl border border-slate-300 bg-white"
                />
              </div>
              <div className="p-4 rounded-xl bg-slate-50 border border-slate-200 flex items-center justify-between">
                <div>
                  <div className="font-bold text-slate-800">عدد أسئلة الفقرة الثانية (اختيار 1-4)</div>
                  <div className="text-xs text-slate-500">المتوفر في البنك: {mcqQuestions.length}</div>
                </div>
                <input
                  type="number"
                  min={0}
                  max={mcqQuestions.length}
                  value={randomMcqCount}
                  onChange={(e) => setRandomMcqCount(Number(e.target.value))}
                  className="w-24 text-center font-bold text-lg px-2 py-2 rounded-xl border border-slate-300 bg-white"
                />
              </div>
            </div>
          ) : (
            <div className="space-y-4">
              {[
                { title: 'الفقرة الأولى: أسئلة الصواب والخطأ (صح / خطأ)', items: tfQuestions, badgeCls: 'bg-emerald-50 text-emerald-800' },
                { title: 'الفقرة الثانية: أسئلة الاختيار من متعدد (1، 2، 3، 4)', items: mcqQuestions, badgeCls: 'bg-blue-50 text-blue-800' },
              ].map((sec) => (
                <div key={sec.title} className="border border-slate-200 rounded-xl overflow-hidden">
                  <div className={`px-4 py-2.5 font-extrabold text-sm ${sec.badgeCls}`}>
                    {sec.title} ({sec.items.length} سؤال في البنك)
                  </div>
                  <table className="w-full text-sm text-right">
                    <tbody className="divide-y divide-slate-100">
                      {sec.items.map((q) => {
                        const checked = selectedIds[q.id] !== undefined;
                        return (
                          <tr key={q.id} className={checked ? 'bg-blue-50/30' : 'hover:bg-slate-50'}>
                            <td className="px-3 py-2 w-12 text-center">
                              <button type="button" onClick={() => toggleQuestion(q)} className="text-[#1B365D] cursor-pointer">
                                {checked ? <CheckSquare className="w-5 h-5" /> : <Square className="w-5 h-5 text-slate-400" />}
                              </button>
                            </td>
                            <td className="px-3 py-2 font-medium text-slate-800">{q.stem_text}</td>
                            <td className="px-3 py-2 w-16 text-center font-bold text-emerald-700">
                              {CHOICE_AR[q.correct_key] || q.correct_key}
                            </td>
                            <td className="px-3 py-2 w-28 text-center">
                              {gradingMode === 'MANUAL' && checked ? (
                                <input
                                  type="number"
                                  step="0.5"
                                  min="0.5"
                                  value={selectedIds[q.id]}
                                  onChange={(e) =>
                                    setSelectedIds((prev) => ({
                                      ...prev,
                                      [q.id]: parseFloat(e.target.value) || 1,
                                    }))
                                  }
                                  className="w-16 text-center px-2 py-1 rounded-lg border border-slate-300 bg-white font-bold"
                                />
                              ) : (
                                <span className="text-xs text-slate-500 font-bold">
                                  {gradingMode === 'AUTO'
                                    ? q.question_type === 'TRUE_FALSE'
                                      ? `${autoTfPerQ} تلقائي`
                                      : `${autoMcqPerQ} تلقائي`
                                    : `${q.default_weight}`}
                                </span>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                      {sec.items.length === 0 && (
                        <tr>
                          <td colSpan={4} className="px-4 py-4 text-center text-xs text-slate-400">
                            لا توجد أسئلة من هذا النمط في بنك المادة الحالية.
                          </td>
                        </tr>
                      )}
                    </tbody>
                  </table>
                </div>
              ))}
            </div>
          )}

          <div className="flex justify-end pt-2">
            <button
              type="submit"
              disabled={submitting || selectedTfCount + selectedMcqCount === 0}
              className="inline-flex items-center gap-2 bg-teal-600 hover:bg-teal-700 disabled:opacity-50 text-white font-extrabold px-6 py-3 rounded-xl shadow-sm transition cursor-pointer"
            >
              <Printer className="w-5 h-5" />
              <span>{submitting ? 'جاري توليد النماذج وأوراق QR...' : 'توليد وطباعة النماذج وأوراق الإجابة PDF'}</span>
            </button>
          </div>
        </div>
      </form>
    </div>
  );
};
