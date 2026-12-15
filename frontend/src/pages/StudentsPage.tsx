import React, { useEffect, useState } from 'react';
import { Upload, Download, UserPlus, Trash2, Search, FileSpreadsheet } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { AcademicUnit, ImportResult, Student } from '../types';
import { Modal } from '../components/Modal';

export const StudentsPage: React.FC = () => {
  const [units, setUnits] = useState<AcademicUnit[]>([]);
  const [students, setStudents] = useState<Student[]>([]);
  const [filterUnit, setFilterUnit] = useState('');
  const [search, setSearch] = useState('');

  const [showAdd, setShowAdd] = useState(false);
  const [showImport, setShowImport] = useState(false);

  const [newCode, setNewCode] = useState('');
  const [newName, setNewName] = useState('');
  const [newUnitId, setNewUnitId] = useState('');
  const [newPhone, setNewPhone] = useState('');
  const [createPortal, setCreatePortal] = useState(false);
  const [portalPwd, setPortalPwd] = useState('1234');

  const [importUnitId, setImportUnitId] = useState('');
  const [importFile, setImportFile] = useState<File | null>(null);
  const [importResult, setImportResult] = useState<ImportResult | null>(null);
  const [importing, setImporting] = useState(false);
  const [error, setError] = useState('');

  const loadUnits = async () => {
    const u = await apiFetch<AcademicUnit[]>('/api/academic-units');
    setUnits(u);
    const leaf = u.find((x) => x.unit_level === 'section' || x.unit_level === 'group') || u[0];
    if (leaf) {
      if (!newUnitId) setNewUnitId(leaf.id);
      if (!importUnitId) setImportUnitId(leaf.id);
    }
  };

  const loadStudents = async () => {
    const params = new URLSearchParams();
    if (filterUnit) params.set('academic_unit_id', filterUnit);
    if (search.trim()) params.set('search', search.trim());
    const data = await apiFetch<Student[]>(`/api/students?${params.toString()}`);
    setStudents(data);
  };

  useEffect(() => {
    loadUnits().catch((e) => setError(e.message));
  }, []);

  useEffect(() => {
    loadStudents().catch((e) => setError(e.message));
  }, [filterUnit, search]);

  const handleAddStudent = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    try {
      await apiFetch('/api/students', {
        method: 'POST',
        body: JSON.stringify({
          academic_unit_id: newUnitId,
          student_code: newCode,
          full_name: newName,
          guardian_phone: newPhone || null,
          create_portal_account: createPortal,
          portal_password: createPortal ? portalPwd : null,
        }),
      });
      setNewCode('');
      setNewName('');
      setNewPhone('');
      setCreatePortal(false);
      setShowAdd(false);
      await loadStudents();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إضافة الطالب');
    }
  };

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!importFile || !importUnitId) return;
    setImporting(true);
    setImportResult(null);
    setError('');
    try {
      const fd = new FormData();
      fd.append('academic_unit_id', importUnitId);
      fd.append('file', importFile);
      const res = await apiFetch<ImportResult>('/api/students/import', {
        method: 'POST',
        body: fd,
      });
      setImportResult(res);
      await loadStudents();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر استيراد الملف');
    } finally {
      setImporting(false);
    }
  };

  const handleDelete = async (id: string) => {
    if (!confirm('هل تريد حذف سجل الطالب؟')) return;
    await apiFetch(`/api/students/${id}`, { method: 'DELETE' });
    await loadStudents();
  };

  return (
    <div className="space-y-5">
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">إدارة الطلاب والاستيراد من Excel</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            أضف الطلاب يدوياً أو استورد قوائمهم دفعة واحدة من ملفات Excel/CSV مع منع التكرار تلقائياً.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={() => downloadProtectedFile('/api/students/template', 'seas_students_template.xlsx')}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl border border-slate-300 bg-white hover:bg-slate-50 text-slate-700 text-sm font-bold cursor-pointer"
          >
            <Download className="w-4 h-4 text-teal-600" />
            <span>تحميل قالب Excel</span>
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
            <span>استيراد Excel / CSV</span>
          </button>
          <button
            type="button"
            onClick={() => setShowAdd(true)}
            className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-bold cursor-pointer"
          >
            <UserPlus className="w-4 h-4" />
            <span>إضافة طالب</span>
          </button>
        </div>
      </div>

      {error && <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      {/* Filter Bar */}
      <div className="bg-white border border-slate-200 rounded-2xl p-4 flex flex-col sm:flex-row gap-3">
        <div className="relative flex-1">
          <Search className="w-4 h-4 text-slate-400 absolute right-3.5 top-3" />
          <input
            type="text"
            placeholder="بحث باسم الطالب أو الرقم المدرسي..."
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full pr-10 pl-3 py-2 rounded-xl border border-slate-300 text-sm outline-none focus:border-[#1B365D]"
          />
        </div>
        <select
          value={filterUnit}
          onChange={(e) => setFilterUnit(e.target.value)}
          className="px-3.5 py-2 rounded-xl border border-slate-300 text-sm bg-white min-w-52"
        >
          <option value="">جميع الشعب والمجموعات</option>
          {units.map((u) => (
            <option key={u.id} value={u.id}>
              {u.name} ({u.student_count})
            </option>
          ))}
        </select>
      </div>

      {/* Table */}
      <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
        <div className="overflow-x-auto">
          <table className="w-full text-sm text-right">
            <thead className="bg-[#1B365D] text-white">
              <tr>
                <th className="px-4 py-3 font-bold">#</th>
                <th className="px-4 py-3 font-bold">الرقم المدرسي / المتدرب</th>
                <th className="px-4 py-3 font-bold">الاسم الكامل</th>
                <th className="px-4 py-3 font-bold">الشعبة / المجموعة</th>
                <th className="px-4 py-3 font-bold text-center">إجراءات</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100">
              {students.map((st, idx) => (
                <tr key={st.id} className="hover:bg-slate-50">
                  <td className="px-4 py-3 text-slate-500">{idx + 1}</td>
                  <td className="px-4 py-3 font-mono font-bold text-[#1B365D]">{st.student_code}</td>
                  <td className="px-4 py-3 font-semibold text-slate-800">{st.full_name}</td>
                  <td className="px-4 py-3">
                    <span className="px-2.5 py-1 rounded-full bg-teal-50 text-teal-800 text-xs font-semibold">
                      {st.academic_unit_name || '-'}
                    </span>
                  </td>
                  <td className="px-4 py-3 text-center">
                    <button
                      type="button"
                      onClick={() => handleDelete(st.id)}
                      className="p-1.5 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-lg cursor-pointer"
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </td>
                </tr>
              ))}
              {students.length === 0 && (
                <tr>
                  <td colSpan={5} className="px-4 py-10 text-center text-slate-500">
                    لا يوجد طلاب مطابقون للبحث الحالي.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </div>

      {/* Add Student Modal */}
      <Modal open={showAdd} title="إضافة طالب / متدرب جديد" onClose={() => setShowAdd(false)}>
        <form onSubmit={handleAddStudent} className="space-y-4">
          <div>
            <label className="block text-sm font-semibold mb-1">الشعبة أو المجموعة</label>
            <select
              value={newUnitId}
              onChange={(e) => setNewUnitId(e.target.value)}
              required
              className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm"
            >
              {units.map((u) => (
                <option key={u.id} value={u.id}>
                  {u.name}
                </option>
              ))}
            </select>
          </div>
          <div>
            <label className="block text-sm font-semibold mb-1">الرقم المدرسي / التعريفي (فريد)</label>
            <input
              type="text"
              value={newCode}
              onChange={(e) => setNewCode(e.target.value)}
              required
              placeholder="مثال: 2026099"
              className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm"
            />
          </div>
          <div>
            <label className="block text-sm font-semibold mb-1">الاسم الكامل</label>
            <input
              type="text"
              value={newName}
              onChange={(e) => setNewName(e.target.value)}
              required
              placeholder="الاسم الرباعي للطالب"
              className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm"
            />
          </div>
          <div>
            <label className="block text-sm font-semibold mb-1">جوال ولي الأمر (اختياري)</label>
            <input
              type="text"
              value={newPhone}
              onChange={(e) => setNewPhone(e.target.value)}
              placeholder="05XXXXXXXX"
              className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm"
            />
          </div>
          <div className="p-3 rounded-xl bg-slate-50 border border-slate-200 space-y-2">
            <label className="flex items-center gap-2 text-xs font-bold text-slate-700 cursor-pointer">
              <input type="checkbox" checked={createPortal} onChange={(e) => setCreatePortal(e.target.checked)} className="w-4 h-4 accent-[#1B365D]" />
              <span>إنشاء حساب بوابة (الطالب / ولي الأمر) — اسم المستخدم هو الرقم المدرسي</span>
            </label>
            {createPortal && (
              <input
                type="text"
                value={portalPwd}
                onChange={(e) => setPortalPwd(e.target.value)}
                placeholder="كلمة مرور البوابة (مثلاً 1234)"
                className="w-full px-3 py-2 rounded-lg border border-slate-300 text-xs bg-white"
              />
            )}
          </div>
          <div className="flex justify-end gap-2 pt-2">
            <button
              type="button"
              onClick={() => setShowAdd(false)}
              className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer"
            >
              إلغاء
            </button>
            <button
              type="submit"
              className="px-5 py-2 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer"
            >
              حفظ الطالب
            </button>
          </div>
        </form>
      </Modal>

      {/* Import Excel Modal */}
      <Modal open={showImport} title="استيراد قائمة طلاب من Excel أو CSV" onClose={() => setShowImport(false)}>
        <form onSubmit={handleImport} className="space-y-4">
          <div className="p-3.5 rounded-xl bg-blue-50 border border-blue-200 text-xs text-blue-900 flex items-center gap-2">
            <FileSpreadsheet className="w-5 h-5 shrink-0 text-blue-700" />
            <span>
              يدعم النظام ملفات <strong>.xlsx</strong> و <strong>.csv</strong> بعمودين: (الرقم المدرسي، الاسم الكامل) مع فحص تلقائي لمنع التكرار.
            </span>
          </div>

          <div>
            <label className="block text-sm font-semibold mb-1">الشعبة / المجموعة المستهدفة</label>
            <select
              value={importUnitId}
              onChange={(e) => setImportUnitId(e.target.value)}
              required
              className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm"
            >
              {units.map((u) => (
                <option key={u.id} value={u.id}>
                  {u.name}
                </option>
              ))}
            </select>
          </div>

          <div>
            <label className="block text-sm font-semibold mb-1">اختر الملف</label>
            <input
              type="file"
              accept=".xlsx,.csv"
              onChange={(e) => setImportFile(e.target.files?.[0] || null)}
              required
              className="w-full p-3 border-2 border-dashed border-slate-300 rounded-xl text-sm bg-slate-50"
            />
          </div>

          {importResult && (
            <div className="p-3.5 rounded-xl bg-emerald-50 border border-emerald-200 text-sm space-y-1">
              <div className="font-bold text-emerald-800">
                تم استيراد {importResult.imported_count} طالب بنجاح (تم تخطي {importResult.skipped_count}).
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

          <div className="flex justify-end gap-2 pt-2">
            <button
              type="button"
              onClick={() => setShowImport(false)}
              className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer"
            >
              إغلاق
            </button>
            <button
              type="submit"
              disabled={importing || !importFile}
              className="px-5 py-2 rounded-xl bg-teal-600 hover:bg-teal-700 disabled:opacity-60 text-white text-sm font-bold cursor-pointer"
            >
              {importing ? 'جاري الاستيراد...' : 'بدء الاستيراد'}
            </button>
          </div>
        </form>
      </Modal>
    </div>
  );
};
