import React, { useEffect, useState } from 'react';
import { Download, Upload, UserPlus, Link2, X, FileSpreadsheet } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { AcademicUnit, ImportResult, Subject, Teacher } from '../types';
import { Modal } from '../components/Modal';

/**
 * Teachers Management, Relational Assignments (Subjects <-> Sections/Groups),
 * and Bulk Excel Import (Req 2).
 */
export const TeachersPage: React.FC = () => {
  const [teachers, setTeachers] = useState<Teacher[]>([]);
  const [subjects, setSubjects] = useState<Subject[]>([]);
  const [units, setUnits] = useState<AcademicUnit[]>([]);

  const [showAdd, setShowAdd] = useState(false);
  const [showImport, setShowImport] = useState(false);
  const [assignModalTeacher, setAssignModalTeacher] = useState<Teacher | null>(null);

  const [fullName, setFullName] = useState('');
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [initSubjectId, setInitSubjectId] = useState('');
  const [initUnitId, setInitUnitId] = useState('');

  const [addSubjId, setAddSubjId] = useState('');
  const [addUnitId, setAddUnitId] = useState('');

  const [importFile, setImportFile] = useState<File | null>(null);
  const [importResult, setImportResult] = useState<ImportResult | null>(null);
  const [importing, setImporting] = useState(false);
  const [error, setError] = useState('');

  const loadAll = async () => {
    const [tList, sList, uList] = await Promise.all([
      apiFetch<Teacher[]>('/api/teachers'),
      apiFetch<Subject[]>('/api/subjects'),
      apiFetch<AcademicUnit[]>('/api/academic-units'),
    ]);
    setTeachers(tList);
    setSubjects(sList);
    setUnits(uList);
    if (sList.length > 0) {
      if (!initSubjectId) setInitSubjectId(sList[0].id);
      if (!addSubjId) setAddSubjId(sList[0].id);
    }
    const leaf = uList.find((u) => u.unit_level === 'section' || u.unit_level === 'group') || uList[0];
    if (leaf) {
      if (!initUnitId) setInitUnitId(leaf.id);
      if (!addUnitId) setAddUnitId(leaf.id);
    }
  };

  useEffect(() => {
    loadAll().catch((e) => setError(e.message));
  }, []);

  const handleCreateTeacher = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    try {
      const assignments = initSubjectId && initUnitId ? [{ subject_id: initSubjectId, academic_unit_id: initUnitId }] : [];
      await apiFetch('/api/teachers', {
        method: 'POST',
        body: JSON.stringify({ full_name: fullName, username, password, assignments }),
      });
      setFullName('');
      setUsername('');
      setPassword('');
      setShowAdd(false);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إضافة المعلم');
    }
  };

  const handleAddAssignment = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!assignModalTeacher || !addSubjId || !addUnitId) return;
    setError('');
    try {
      const updated = await apiFetch<Teacher>(`/api/teachers/${assignModalTeacher.id}/assignments`, {
        method: 'POST',
        body: JSON.stringify({ subject_id: addSubjId, academic_unit_id: addUnitId }),
      });
      setAssignModalTeacher(updated);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر ربط المادة والشعبة');
    }
  };

  const handleRemoveAssignment = async (assignmentId: string) => {
    await apiFetch(`/api/teachers/assignments/${assignmentId}`, { method: 'DELETE' });
    await loadAll();
    if (assignModalTeacher) {
      setAssignModalTeacher((prev) =>
        prev ? { ...prev, assignments: prev.assignments.filter((a) => a.id !== assignmentId) } : null
      );
    }
  };

  const handleImportExcel = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!importFile) return;
    setImporting(true);
    setImportResult(null);
    setError('');
    try {
      const fd = new FormData();
      fd.append('file', importFile);
      const res = await apiFetch<ImportResult>('/api/teachers/import', { method: 'POST', body: fd });
      setImportResult(res);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر استيراد ملف المدرسين');
    } finally {
      setImporting(false);
    }
  };

  return (
    <div className="space-y-5">
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">إدارة المدرسين والربط العلائقي (المواد والشعب)</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            أضف المدرسين أو استوردهم من Excel مع ربط كل معلم بالمواد الدراسية والشعب/المجموعات التي يدرّسها.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={() => downloadProtectedFile('/api/teachers/template', 'seas_teachers_template.xlsx')}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl border border-slate-300 bg-white hover:bg-slate-50 text-sm font-bold cursor-pointer"
          >
            <Download className="w-4 h-4 text-teal-600" />
            <span>قالب Excel للمدرسين</span>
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
            <span>استيراد Excel</span>
          </button>
          <button
            type="button"
            onClick={() => setShowAdd(true)}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-bold cursor-pointer"
          >
            <UserPlus className="w-4 h-4" />
            <span>إضافة معلم</span>
          </button>
        </div>
      </div>

      {error && <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
        {teachers.map((t) => (
          <div key={t.id} className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-3">
            <div className="flex items-start justify-between gap-2">
              <div>
                <h3 className="font-extrabold text-lg text-[#1B365D]">{t.full_name}</h3>
                <div className="text-xs text-slate-500 font-mono">اسم المستخدم: {t.username}</div>
              </div>
              <button
                type="button"
                onClick={() => setAssignModalTeacher(t)}
                className="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-xl bg-teal-50 hover:bg-teal-100 text-teal-800 border border-teal-200 text-xs font-bold cursor-pointer"
              >
                <Link2 className="w-3.5 h-3.5" />
                <span>ربط مادة / شعبة</span>
              </button>
            </div>

            <div>
              <div className="text-xs font-bold text-slate-500 mb-2">
                المواد والشعب المسندة ({t.assignments.length}):
              </div>
              {t.assignments.length === 0 ? (
                <div className="text-xs text-slate-400 bg-slate-50 p-2.5 rounded-lg">
                  لم تُسند مواد أو شعب لهذا المعلم بعد.
                </div>
              ) : (
                <div className="flex flex-wrap gap-2">
                  {t.assignments.map((a) => (
                    <span
                      key={a.id}
                      className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-blue-50 border border-blue-200 text-blue-900 text-xs font-bold"
                    >
                      <span>{a.subject_name} — {a.academic_unit_name}</span>
                      <button
                        type="button"
                        onClick={() => handleRemoveAssignment(a.id)}
                        className="text-blue-400 hover:text-rose-600 cursor-pointer"
                      >
                        <X className="w-3.5 h-3.5" />
                      </button>
                    </span>
                  ))}
                </div>
              )}
            </div>
          </div>
        ))}
        {teachers.length === 0 && (
          <div className="md:col-span-2 bg-white border border-dashed border-slate-300 rounded-2xl p-10 text-center text-slate-500">
            لا يوجد مدرسون مسجّلون بعد. أضف معلماً يدوياً أو استورد قالب Excel.
          </div>
        )}
      </div>

      {/* Add Teacher Modal */}
      <Modal open={showAdd} title="إضافة معلم جديد مع ربطه بالمادة والشعبة" onClose={() => setShowAdd(false)}>
        <form onSubmit={handleCreateTeacher} className="space-y-4">
          <div>
            <label className="block text-xs font-bold mb-1">الاسم الكامل للمعلم *</label>
            <input type="text" value={fullName} onChange={(e) => setFullName(e.target.value)} required className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm" />
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div>
              <label className="block text-xs font-bold mb-1">اسم المستخدم *</label>
              <input type="text" dir="ltr" value={username} onChange={(e) => setUsername(e.target.value)} required className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm font-mono" />
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">كلمة المرور *</label>
              <input type="password" value={password} onChange={(e) => setPassword(e.target.value)} required minLength={4} className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm" />
            </div>
          </div>
          <div className="grid grid-cols-2 gap-3 pt-2 border-t border-slate-100">
            <div>
              <label className="block text-xs font-bold mb-1">المادة المسندة الأولى</label>
              <select value={initSubjectId} onChange={(e) => setInitSubjectId(e.target.value)} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                <option value="">بدون تحديد الآن</option>
                {subjects.map((s) => (
                  <option key={s.id} value={s.id}>{s.name}</option>
                ))}
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">الشعبة / المجموعة</label>
              <select value={initUnitId} onChange={(e) => setInitUnitId(e.target.value)} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                <option value="">بدون تحديد الآن</option>
                {units.map((u) => (
                  <option key={u.id} value={u.id}>{u.name}</option>
                ))}
              </select>
            </div>
          </div>
          <div className="flex justify-end gap-2">
            <button type="button" onClick={() => setShowAdd(false)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إلغاء</button>
            <button type="submit" className="px-5 py-2 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer">حفظ المعلم</button>
          </div>
        </form>
      </Modal>

      {/* Assign Subject + Unit Modal */}
      <Modal
        open={Boolean(assignModalTeacher)}
        title={`إسناد مواد وشعب للمعلم: ${assignModalTeacher?.full_name || ''}`}
        onClose={() => setAssignModalTeacher(null)}
      >
        <form onSubmit={handleAddAssignment} className="space-y-4">
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
            <div>
              <label className="block text-xs font-bold mb-1">المادة الدراسية</label>
              <select value={addSubjId} onChange={(e) => setAddSubjId(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                {subjects.map((s) => (
                  <option key={s.id} value={s.id}>{s.name}</option>
                ))}
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">الشعبة / المجموعة</label>
              <select value={addUnitId} onChange={(e) => setAddUnitId(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                {units.map((u) => (
                  <option key={u.id} value={u.id}>{u.name}</option>
                ))}
              </select>
            </div>
          </div>
          <button type="submit" className="w-full py-2.5 rounded-xl bg-teal-600 text-white font-bold text-sm cursor-pointer">
            + إضافة الربط
          </button>
        </form>
      </Modal>

      {/* Import Teachers Excel Modal */}
      <Modal open={showImport} title="استيراد المدرسين وعلاقاتهم من Excel" onClose={() => setShowImport(false)}>
        <form onSubmit={handleImportExcel} className="space-y-4">
          <div className="p-3.5 rounded-xl bg-blue-50 border border-blue-200 text-xs text-blue-900 flex items-start gap-2">
            <FileSpreadsheet className="w-5 h-5 shrink-0 text-blue-700" />
            <span>
              يقرأ النظام تلقائياً: (الاسم الكامل، اسم المستخدم، كلمة المرور، أسماء المواد، وأسماء الشعب/المجموعات) وينشئ الحسابات ويربطها علائقياً فورياً.
            </span>
          </div>
          <input
            type="file"
            accept=".xlsx,.csv"
            required
            onChange={(e) => setImportFile(e.target.files?.[0] || null)}
            className="w-full p-3 border-2 border-dashed border-slate-300 rounded-xl text-sm bg-slate-50"
          />
          {importResult && (
            <div className="p-3.5 rounded-xl bg-emerald-50 border border-emerald-200 text-sm space-y-1">
              <div className="font-bold text-emerald-800">
                تم استيراد {importResult.imported_count} معلم بنجاح (تخطّي {importResult.skipped_count}).
              </div>
              {importResult.errors.length > 0 && (
                <ul className="list-disc list-inside text-xs text-amber-800 max-h-28 overflow-y-auto">
                  {importResult.errors.map((er, i) => (
                    <li key={i}>{er}</li>
                  ))}
                </ul>
              )}
            </div>
          )}
          <div className="flex justify-end gap-2">
            <button type="button" onClick={() => setShowImport(false)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إغلاق</button>
            <button type="submit" disabled={importing || !importFile} className="px-5 py-2 rounded-xl bg-teal-600 text-white text-sm font-bold disabled:opacity-60 cursor-pointer">
              {importing ? 'جاري الاستيراد...' : 'بدء الاستيراد'}
            </button>
          </div>
        </form>
      </Modal>
    </div>
  );
};
