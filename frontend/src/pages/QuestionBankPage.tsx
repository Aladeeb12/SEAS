import React, { useEffect, useState } from 'react';
import { Plus, Upload, Download, Trash2, Search, CheckCircle2 } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { ImportResult, Question, QuestionType, Subject } from '../types';
import { Modal } from '../components/Modal';

const TYPE_BADGE: Record<QuestionType, { label: string; cls: string }> = {
  TRUE_FALSE: { label: 'الفقرة 1: صح أو خطأ', cls: 'bg-emerald-50 text-emerald-700 border-emerald-200' },
  MCQ: { label: 'الفقرة 2: اختيار من متعدد (1-4)', cls: 'bg-blue-50 text-blue-700 border-blue-200' },
};

const CHOICE_LABEL: Record<string, string> = { '1': '1', '2': '2', '3': '3', '4': '4', T: 'صح', F: 'خطأ' };

export const QuestionBankPage: React.FC = () => {
  const [subjects, setSubjects] = useState<Subject[]>([]);
  const [questions, setQuestions] = useState<Question[]>([]);
  const [filterSubj, setFilterSubj] = useState('');
  const [filterType, setFilterType] = useState('');
  const [search, setSearch] = useState('');

  const [showAdd, setShowAdd] = useState(false);
  const [showImport, setShowImport] = useState(false);

  const [formSubj, setFormSubj] = useState('');
  const [formType, setFormType] = useState<QuestionType>('MCQ');
  const [formStem, setFormStem] = useState('');
  const [opt1, setOpt1] = useState('');
  const [opt2, setOpt2] = useState('');
  const [opt3, setOpt3] = useState('');
  const [opt4, setOpt4] = useState('');
  const [correctKey, setCorrectKey] = useState('1');
  const [weight, setWeight] = useState('1');

  const [importSubj, setImportSubj] = useState('');
  const [importFile, setImportFile] = useState<File | null>(null);
  const [importResult, setImportResult] = useState<ImportResult | null>(null);
  const [importing, setImporting] = useState(false);
  const [error, setError] = useState('');

  const loadSubjects = async () => {
    const s = await apiFetch<Subject[]>('/api/subjects?assigned_only=true');
    setSubjects(s);
    if (s.length > 0) {
      if (!formSubj) setFormSubj(s[0].id);
      if (!importSubj) setImportSubj(s[0].id);
    }
  };

  const loadQuestions = async () => {
    const params = new URLSearchParams();
    if (filterSubj) params.set('subject_id', filterSubj);
    if (filterType) params.set('question_type', filterType);
    if (search.trim()) params.set('search', search.trim());
    const q = await apiFetch<Question[]>(`/api/questions?${params.toString()}`);
    setQuestions(q);
  };

  useEffect(() => {
    loadSubjects().catch((e) => setError(e.message));
  }, []);

  useEffect(() => {
    loadQuestions().catch((e) => setError(e.message));
  }, [filterSubj, filterType, search]);

  const handleTypeChange = (t: QuestionType) => {
    setFormType(t);
    setCorrectKey(t === 'TRUE_FALSE' ? 'T' : '1');
  };

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    const options: Record<string, string> =
      formType === 'TRUE_FALSE'
        ? { T: 'صح', F: 'خطأ' }
        : Object.fromEntries(
            [
              ['1', opt1.trim()],
              ['2', opt2.trim()],
              ['3', opt3.trim()],
              ['4', opt4.trim()],
            ].filter(([, v]) => v.length > 0)
          );

    try {
      await apiFetch('/api/questions', {
        method: 'POST',
        body: JSON.stringify({
          subject_id: formSubj,
          question_type: formType,
          stem_text: formStem,
          options,
          correct_key: correctKey,
          default_weight: parseFloat(weight) || 1,
        }),
      });
      setFormStem('');
      setOpt1('');
      setOpt2('');
      setOpt3('');
      setOpt4('');
      setShowAdd(false);
      await loadQuestions();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إضافة السؤال');
    }
  };

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!importFile || !importSubj) return;
    setImporting(true);
    setImportResult(null);
    setError('');
    try {
      const fd = new FormData();
      fd.append('subject_id', importSubj);
      fd.append('file', importFile);
      const res = await apiFetch<ImportResult>('/api/questions/import', { method: 'POST', body: fd });
      setImportResult(res);
      await loadQuestions();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر الاستيراد');
    } finally {
      setImporting(false);
    }
  };

  const handleDelete = async (id: string) => {
    if (!confirm('هل تريد حذف هذا السؤال من البنك؟')) return;
    await apiFetch(`/api/questions/${id}`, { method: 'DELETE' });
    await loadQuestions();
  };

  return (
    <div className="space-y-5">
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">بنك الأسئلة المنظم (فقرتان: صح/خطأ + اختيار 1-4)</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            الفقرة الأولى: أسئلة الصواب والخطأ، والفقرة الثانية: أسئلة الاختيار من متعدد المرقّمة (1، 2، 3، 4).
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={() => downloadProtectedFile('/api/questions/template/excel', 'seas_questions_template.xlsx')}
            className="inline-flex items-center gap-1.5 px-3 py-2 rounded-xl border border-slate-300 bg-white hover:bg-slate-50 text-xs font-bold cursor-pointer"
          >
            <Download className="w-3.5 h-3.5 text-emerald-600" />
            <span>قالب Excel</span>
          </button>
          <button
            type="button"
            onClick={() => downloadProtectedFile('/api/questions/template/word', 'seas_questions_template.docx')}
            className="inline-flex items-center gap-1.5 px-3 py-2 rounded-xl border border-slate-300 bg-white hover:bg-slate-50 text-xs font-bold cursor-pointer"
          >
            <Download className="w-3.5 h-3.5 text-blue-600" />
            <span>قالب Word</span>
          </button>
          <button
            type="button"
            onClick={() => {
              setImportResult(null);
              setShowImport(true);
            }}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-teal-600 hover:bg-teal-700 text-white text-sm font-bold cursor-pointer"
          >
            <Upload className="w-4 h-4" />
            <span>استيراد Word / Excel</span>
          </button>
          <button
            type="button"
            onClick={() => setShowAdd(true)}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-bold cursor-pointer"
          >
            <Plus className="w-4 h-4" />
            <span>سؤال جديد</span>
          </button>
        </div>
      </div>

      {error && <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      <div className="bg-white border border-slate-200 rounded-2xl p-4 grid grid-cols-1 md:grid-cols-4 gap-3">
        <div className="relative md:col-span-2">
          <Search className="w-4 h-4 text-slate-400 absolute right-3.5 top-3" />
          <input
            type="text"
            placeholder="ابحث في نص السؤال..."
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full pr-10 pl-3 py-2 rounded-xl border border-slate-300 text-sm outline-none focus:border-[#1B365D]"
          />
        </div>
        <select value={filterSubj} onChange={(e) => setFilterSubj(e.target.value)} className="px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
          <option value="">جميع المواد</option>
          {subjects.map((s) => (
            <option key={s.id} value={s.id}>{s.name}</option>
          ))}
        </select>
        <select value={filterType} onChange={(e) => setFilterType(e.target.value)} className="px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
          <option value="">كل الفقرتين</option>
          <option value="TRUE_FALSE">الفقرة 1: صح أو خطأ</option>
          <option value="MCQ">الفقرة 2: اختيار من متعدد (1-4)</option>
        </select>
      </div>

      <div className="space-y-3">
        {questions.map((q, idx) => {
          const badge = TYPE_BADGE[q.question_type] || TYPE_BADGE.MCQ;
          return (
            <div key={q.id} className="bg-white border border-slate-200 rounded-2xl p-4 shadow-xs">
              <div className="flex items-start justify-between gap-3">
                <div className="space-y-2 flex-1">
                  <div className="flex flex-wrap items-center gap-2 text-xs">
                    <span className="font-bold text-slate-400">#{idx + 1}</span>
                    <span className={`px-2.5 py-0.5 rounded-full border font-bold ${badge.cls}`}>{badge.label}</span>
                    <span className="px-2.5 py-0.5 rounded-full bg-slate-100 text-slate-700 font-semibold">{q.subject_name}</span>
                    <span className="px-2 py-0.5 rounded-full bg-indigo-50 text-indigo-700 font-bold">{q.default_weight} درجة</span>
                  </div>
                  <p className="font-bold text-slate-900 leading-relaxed">{q.stem_text}</p>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2 pt-1">
                    {Object.entries(q.options).map(([k, val]) => {
                      const isCorrect = k === q.correct_key;
                      return (
                        <div
                          key={k}
                          className={`flex items-center gap-2 px-3 py-1.5 rounded-lg text-sm border ${
                            isCorrect ? 'bg-emerald-50 border-emerald-300 text-emerald-900 font-bold' : 'bg-slate-50 border-slate-200 text-slate-700'
                          }`}
                        >
                          <span className="w-6 h-6 rounded-full bg-white border border-current flex items-center justify-center text-xs font-bold shrink-0">
                            {CHOICE_LABEL[k] || k}
                          </span>
                          <span className="flex-1">{val}</span>
                          {isCorrect && <CheckCircle2 className="w-4 h-4 text-emerald-600 shrink-0" />}
                        </div>
                      );
                    })}
                  </div>
                </div>
                <button type="button" onClick={() => handleDelete(q.id)} className="p-2 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-lg cursor-pointer">
                  <Trash2 className="w-4 h-4" />
                </button>
              </div>
            </div>
          );
        })}
        {questions.length === 0 && (
          <div className="bg-white border border-dashed border-slate-300 rounded-2xl p-10 text-center text-slate-500">
            لا توجد أسئلة مطابقة.
          </div>
        )}
      </div>

      {/* Add Question Modal */}
      <Modal open={showAdd} title="إضافة سؤال جديد إلى البنك" onClose={() => setShowAdd(false)} maxWidthClass="max-w-2xl">
        <form onSubmit={handleCreate} className="space-y-4">
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
            <div>
              <label className="block text-xs font-bold mb-1">المادة</label>
              <select value={formSubj} onChange={(e) => setFormSubj(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                {subjects.map((s) => (
                  <option key={s.id} value={s.id}>{s.name}</option>
                ))}
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">الفقرة / النوع</label>
              <select value={formType} onChange={(e) => handleTypeChange(e.target.value as QuestionType)} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                <option value="TRUE_FALSE">الفقرة 1: صح أو خطأ</option>
                <option value="MCQ">الفقرة 2: اختيار من متعدد (1، 2، 3، 4)</option>
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">الدرجة الافتراضية (للتوزيع اليدوي)</label>
              <input type="number" step="0.5" min="0.5" value={weight} onChange={(e) => setWeight(e.target.value)} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm" />
            </div>
          </div>

          <div>
            <label className="block text-xs font-bold mb-1">نص السؤال</label>
            <textarea rows={2} value={formStem} onChange={(e) => setFormStem(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm" />
          </div>

          {formType === 'TRUE_FALSE' ? (
            <div className="flex gap-3">
              {[{ k: 'T', label: 'صح (ص)' }, { k: 'F', label: 'خطأ (خ)' }].map((opt) => (
                <button
                  key={opt.k}
                  type="button"
                  onClick={() => setCorrectKey(opt.k)}
                  className={`flex-1 py-2.5 rounded-xl border font-bold text-sm cursor-pointer ${
                    correctKey === opt.k ? 'bg-emerald-600 text-white border-emerald-600' : 'bg-slate-50 text-slate-700 border-slate-300'
                  }`}
                >
                  {opt.label}
                </button>
              ))}
            </div>
          ) : (
            <div className="space-y-3">
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <input type="text" placeholder="الخيار (1) *" value={opt1} onChange={(e) => setOpt1(e.target.value)} required className="px-3 py-2 rounded-xl border border-slate-300 text-sm" />
                <input type="text" placeholder="الخيار (2) *" value={opt2} onChange={(e) => setOpt2(e.target.value)} required className="px-3 py-2 rounded-xl border border-slate-300 text-sm" />
                <input type="text" placeholder="الخيار (3) *" value={opt3} onChange={(e) => setOpt3(e.target.value)} required className="px-3 py-2 rounded-xl border border-slate-300 text-sm" />
                <input type="text" placeholder="الخيار (4) *" value={opt4} onChange={(e) => setOpt4(e.target.value)} required className="px-3 py-2 rounded-xl border border-slate-300 text-sm" />
              </div>
              <div>
                <label className="block text-xs font-bold mb-1">رقم الإجابة الصحيحة (1 - 4)</label>
                <div className="grid grid-cols-4 gap-2">
                  {(['1', '2', '3', '4'] as const).map((k) => (
                    <button
                      key={k}
                      type="button"
                      onClick={() => setCorrectKey(k)}
                      className={`py-2 rounded-xl border font-bold text-sm cursor-pointer ${
                        correctKey === k ? 'bg-emerald-600 text-white border-emerald-600' : 'bg-slate-50 text-slate-700 border-slate-300'
                      }`}
                    >
                      ({k})
                    </button>
                  ))}
                </div>
              </div>
            </div>
          )}

          <div className="flex justify-end gap-2 pt-2">
            <button type="button" onClick={() => setShowAdd(false)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إلغاء</button>
            <button type="submit" className="px-5 py-2 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer">حفظ السؤال</button>
          </div>
        </form>
      </Modal>

      {/* Import Modal */}
      <Modal open={showImport} title="استيراد الأسئلة من Excel أو Word" onClose={() => setShowImport(false)}>
        <form onSubmit={handleImport} className="space-y-4">
          <select value={importSubj} onChange={(e) => setImportSubj(e.target.value)} required className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm">
            {subjects.map((s) => (
              <option key={s.id} value={s.id}>{s.name}</option>
            ))}
          </select>
          <input type="file" accept=".xlsx,.docx" onChange={(e) => setImportFile(e.target.files?.[0] || null)} required className="w-full p-3 border-2 border-dashed border-slate-300 rounded-xl text-sm bg-slate-50" />
          {importResult && (
            <div className="p-3 rounded-xl bg-emerald-50 border border-emerald-200 text-sm">
              <div className="font-bold text-emerald-800">تم استيراد {importResult.imported_count} سؤال (تخطّي {importResult.skipped_count}).</div>
            </div>
          )}
          <div className="flex justify-end gap-2">
            <button type="button" onClick={() => setShowImport(false)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إغلاق</button>
            <button type="submit" disabled={importing || !importFile} className="px-5 py-2 rounded-xl bg-teal-600 text-white text-sm font-bold cursor-pointer">استيراد</button>
          </div>
        </form>
      </Modal>
    </div>
  );
};
