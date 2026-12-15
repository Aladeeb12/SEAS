import React, { useEffect, useState } from 'react';
import { Building2, Plus, Trash2, BookOpen, FolderTree, Save } from 'lucide-react';
import { apiFetch } from '../api/client';
import { AcademicUnit, Institution, InstitutionType, Subject } from '../types';
import { useAuth } from '../context/AuthContext';

const LEVEL_LABELS: Record<string, string> = {
  stage: 'مرحلة دراسية',
  grade: 'صف دراسي',
  section: 'شعبة',
  program: 'برنامج تدريبي',
  level: 'مستوى تدريبي',
  group: 'مجموعة',
};

interface HierarchyPageProps {
  onInstitutionUpdated?: () => void;
}

export const HierarchyPage: React.FC<HierarchyPageProps> = ({ onInstitutionUpdated }) => {
  const { user } = useAuth();
  const [inst, setInst] = useState<Institution | null>(null);
  const [instName, setInstName] = useState('');
  const [instType, setInstType] = useState<InstitutionType>('SCHOOL');

  const [units, setUnits] = useState<AcademicUnit[]>([]);
  const [subjects, setSubjects] = useState<Subject[]>([]);

  const [unitName, setUnitName] = useState('');
  const [unitLevel, setUnitLevel] = useState<AcademicUnit['unit_level']>('section');
  const [parentId, setParentId] = useState('');

  const [subjName, setSubjName] = useState('');
  const [subjCode, setSubjCode] = useState('');
  const [subjUnitId, setSubjUnitId] = useState('');

  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');

  const loadAll = async () => {
    const [instData, uData, sData] = await Promise.all([
      apiFetch<Institution>('/api/institution'),
      apiFetch<AcademicUnit[]>('/api/academic-units'),
      apiFetch<Subject[]>('/api/subjects'),
    ]);
    setInst(instData);
    setInstName(instData.name);
    setInstType(instData.institution_type);
    setUnits(uData);
    setSubjects(sData);
    if (!subjUnitId && uData.length > 0) {
      setSubjUnitId(uData[0].id);
    }
  };

  useEffect(() => {
    loadAll().catch((e) => setError(e.message));
  }, []);

  const allowedLevels: AcademicUnit['unit_level'][] =
    instType === 'SCHOOL' ? ['stage', 'grade', 'section'] : ['program', 'level', 'group'];

  const handleSaveInstitution = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setNotice('');
    try {
      const updated = await apiFetch<Institution>('/api/institution/profile', {
        method: 'PUT',
        body: JSON.stringify({
          name: instName,
          institution_type: instType,
          director_name: inst?.director_name || 'مدير المؤسسة',
          phone: inst?.phone || '0500000000',
          city: inst?.city || 'الرياض',
          address: inst?.address || 'المقر الرئيسي',
          academic_year: inst?.academic_year || '2026',
          enable_student_portal: inst?.enable_student_portal ?? true,
        }),
      });
      setInst(updated);
      setUnitLevel(updated.institution_type === 'SCHOOL' ? 'section' : 'group');
      setNotice('تم حفظ إعدادات المؤسسة بنجاح.');
      onInstitutionUpdated?.();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر الحفظ');
    }
  };

  const handleAddUnit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setNotice('');
    try {
      await apiFetch('/api/academic-units', {
        method: 'POST',
        body: JSON.stringify({
          name: unitName,
          unit_level: unitLevel,
          parent_unit_id: parentId || null,
        }),
      });
      setUnitName('');
      setNotice('تمت إضافة الوحدة الأكاديمية بنجاح.');
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إضافة الوحدة');
    }
  };

  const handleDeleteUnit = async (id: string) => {
    if (!confirm('سيؤدي حذف الوحدة إلى حذف الوحدات الفرعية والطلاب المرتبطين بها. هل تريد المتابعة؟')) return;
    try {
      await apiFetch(`/api/academic-units/${id}`, { method: 'DELETE' });
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر الحذف');
    }
  };

  const handleAddSubject = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setNotice('');
    try {
      await apiFetch('/api/subjects', {
        method: 'POST',
        body: JSON.stringify({
          academic_unit_id: subjUnitId,
          name: subjName,
          code: subjCode || null,
        }),
      });
      setSubjName('');
      setSubjCode('');
      setNotice('تمت إضافة المادة الدراسية بنجاح.');
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إضافة المادة');
    }
  };

  const handleDeleteSubject = async (id: string) => {
    if (!confirm('هل تريد حذف هذه المادة؟')) return;
    try {
      await apiFetch(`/api/subjects/${id}`, { method: 'DELETE' });
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر الحذف');
    }
  };

  const unitNameById = Object.fromEntries(units.map((u) => [u.id, u.name]));

  return (
    <div className="space-y-6">
      <div>
        <h2 className="text-2xl font-extrabold text-[#1B365D]">إدارة الهيكل التعليمي المرن</h2>
        <p className="text-sm text-slate-500 mt-1">
          يدعم النظام المسارين: مسار المدارس (مراحل ← صفوف ← شعب ← مواد) ومسار المعاهد (برامج ← مستويات ← مجموعات ← مواد).
        </p>
      </div>

      {notice && <div className="p-3.5 rounded-xl bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm font-semibold">{notice}</div>}
      {error && <div className="p-3.5 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      {/* Institution profile */}
      <form onSubmit={handleSaveInstitution} className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs">
        <div className="flex items-center gap-2 font-bold text-[#1B365D] mb-4">
          <Building2 className="w-5 h-5 text-teal-600" />
          <span>بيانات المؤسسة التعليمية ونمط الهيكل</span>
        </div>
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4 items-end">
          <div>
            <label className="block text-xs font-bold text-slate-600 mb-1">اسم المدرسة أو المعهد</label>
            <input
              type="text"
              value={instName}
              onChange={(e) => setInstName(e.target.value)}
              disabled={user?.role !== 'ADMIN'}
              className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm focus:border-[#1B365D] outline-none disabled:bg-slate-100"
              required
            />
          </div>
          <div>
            <label className="block text-xs font-bold text-slate-600 mb-1">نوع المؤسسة</label>
            <select
              value={instType}
              onChange={(e) => setInstType(e.target.value as InstitutionType)}
              disabled={user?.role !== 'ADMIN'}
              className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm focus:border-[#1B365D] outline-none disabled:bg-slate-100"
            >
              <option value="SCHOOL">مدرسة (مراحل ← صفوف ← شعب)</option>
              <option value="INSTITUTE">معهد تدريبي / لغات (برامج ← مستويات ← مجموعات)</option>
            </select>
          </div>
          {user?.role === 'ADMIN' && (
            <button
              type="submit"
              className="inline-flex items-center justify-center gap-2 bg-[#1B365D] hover:bg-[#142a4a] text-white font-bold px-4 py-2.5 rounded-xl text-sm transition cursor-pointer"
            >
              <Save className="w-4 h-4" />
              <span>حفظ الإعدادات</span>
            </button>
          )}
        </div>
      </form>

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
        {/* Academic Units */}
        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex items-center gap-2 font-bold text-[#1B365D]">
            <FolderTree className="w-5 h-5 text-teal-600" />
            <span>الوحدات الأكاديمية ({units.length})</span>
          </div>

          <form onSubmit={handleAddUnit} className="grid grid-cols-1 sm:grid-cols-2 gap-3 bg-slate-50 p-3.5 rounded-xl border border-slate-200">
            <input
              type="text"
              placeholder="اسم الوحدة (مثال: الصف التاسع / شعبة ج / المستوى الثاني)"
              value={unitName}
              onChange={(e) => setUnitName(e.target.value)}
              required
              className="sm:col-span-2 px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            />
            <select
              value={unitLevel}
              onChange={(e) => setUnitLevel(e.target.value as AcademicUnit['unit_level'])}
              className="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            >
              {allowedLevels.map((lvl) => (
                <option key={lvl} value={lvl}>
                  {LEVEL_LABELS[lvl]}
                </option>
              ))}
            </select>
            <select
              value={parentId}
              onChange={(e) => setParentId(e.target.value)}
              className="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            >
              <option value="">بدون وحدة أب (جذر)</option>
              {units.map((u) => (
                <option key={u.id} value={u.id}>
                  تابع لـ: {u.name} ({LEVEL_LABELS[u.unit_level]})
                </option>
              ))}
            </select>
            <button
              type="submit"
              className="sm:col-span-2 inline-flex items-center justify-center gap-1.5 bg-teal-600 hover:bg-teal-700 text-white font-bold py-2 rounded-lg text-sm transition cursor-pointer"
            >
              <Plus className="w-4 h-4" />
              <span>إضافة وحدة أكاديمية</span>
            </button>
          </form>

          <div className="divide-y divide-slate-100 max-h-96 overflow-y-auto">
            {units.map((u) => (
              <div key={u.id} className="py-2.5 flex items-center justify-between gap-2">
                <div>
                  <div className="font-bold text-sm text-slate-800">{u.name}</div>
                  <div className="text-xs text-slate-500">
                    <span className="inline-block px-2 py-0.5 rounded bg-slate-100 text-slate-700 ml-2">
                      {LEVEL_LABELS[u.unit_level] || u.unit_level}
                    </span>
                    {u.parent_unit_id && <span>ضمن: {unitNameById[u.parent_unit_id]} • </span>}
                    <span>{u.student_count} طالب</span>
                  </div>
                </div>
                {user?.role === 'ADMIN' && (
                  <button
                    type="button"
                    onClick={() => handleDeleteUnit(u.id)}
                    className="p-1.5 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-lg cursor-pointer"
                  >
                    <Trash2 className="w-4 h-4" />
                  </button>
                )}
              </div>
            ))}
          </div>
        </div>

        {/* Subjects */}
        <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
          <div className="flex items-center gap-2 font-bold text-[#1B365D]">
            <BookOpen className="w-5 h-5 text-teal-600" />
            <span>المواد الدراسية / المقررات ({subjects.length})</span>
          </div>

          <form onSubmit={handleAddSubject} className="grid grid-cols-1 sm:grid-cols-2 gap-3 bg-slate-50 p-3.5 rounded-xl border border-slate-200">
            <input
              type="text"
              placeholder="اسم المادة (مثال: الرياضيات / قواعد اللغة)"
              value={subjName}
              onChange={(e) => setSubjName(e.target.value)}
              required
              className="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            />
            <input
              type="text"
              placeholder="رمز المادة اختياري (مثال: MATH-101)"
              value={subjCode}
              onChange={(e) => setSubjCode(e.target.value)}
              className="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            />
            <select
              value={subjUnitId}
              onChange={(e) => setSubjUnitId(e.target.value)}
              required
              className="sm:col-span-2 px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            >
              <option value="">اختر الصف / المستوى المرتبط...</option>
              {units.map((u) => (
                <option key={u.id} value={u.id}>
                  {u.name} ({LEVEL_LABELS[u.unit_level]})
                </option>
              ))}
            </select>
            <button
              type="submit"
              className="sm:col-span-2 inline-flex items-center justify-center gap-1.5 bg-[#1B365D] hover:bg-[#142a4a] text-white font-bold py-2 rounded-lg text-sm transition cursor-pointer"
            >
              <Plus className="w-4 h-4" />
              <span>إضافة مادة</span>
            </button>
          </form>

          <div className="divide-y divide-slate-100 max-h-96 overflow-y-auto">
            {subjects.map((s) => (
              <div key={s.id} className="py-2.5 flex items-center justify-between gap-2">
                <div>
                  <div className="font-bold text-sm text-slate-800">
                    {s.name} {s.code && <span className="text-xs text-slate-400">({s.code})</span>}
                  </div>
                  <div className="text-xs text-slate-500">
                    الوحدة: {unitNameById[s.academic_unit_id] || '-'} • {s.question_count} سؤال في البنك
                  </div>
                </div>
                <button
                  type="button"
                  onClick={() => handleDeleteSubject(s.id)}
                  className="p-1.5 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-lg cursor-pointer"
                >
                  <Trash2 className="w-4 h-4" />
                </button>
              </div>
            ))}
          </div>
        </div>
      </div>

      {inst && (
        <div className="text-xs text-slate-400 text-left">معرّف المؤسسة: {inst.id}</div>
      )}
    </div>
  );
};
