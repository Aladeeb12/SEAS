import React, { useState } from 'react';
import { Building2, CheckCircle2, LogOut, ShieldAlert } from 'lucide-react';
import { apiFetch } from '../api/client';
import { useAuth } from '../context/AuthContext';
import { InstitutionType } from '../types';

/**
 * Mandatory Institution Onboarding Gate (Req 1):
 * Blocks system access until the Institution Admin completes the full institution profile.
 */
export const OnboardingPage: React.FC = () => {
  const { institution, tenantUsername, user, refreshAuth, logout } = useAuth();

  const [name, setName] = useState(institution?.name || '');
  const [institutionType, setInstitutionType] = useState<InstitutionType>(institution?.institution_type || 'SCHOOL');
  const [directorName, setDirectorName] = useState(institution?.director_name || '');
  const [phone, setPhone] = useState(institution?.phone || '');
  const [city, setCity] = useState(institution?.city || '');
  const [address, setAddress] = useState(institution?.address || '');
  const [academicYear, setAcademicYear] = useState(institution?.academic_year || '1447-1448هـ / 2026م');
  const [enableStudentPortal, setEnableStudentPortal] = useState(institution?.enable_student_portal ?? true);

  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setSaving(true);
    try {
      await apiFetch('/api/institution/profile', {
        method: 'PUT',
        body: JSON.stringify({
          name,
          institution_type: institutionType,
          director_name: directorName,
          phone,
          city,
          address,
          academic_year: academicYear,
          enable_student_portal: enableStudentPortal,
        }),
      });
      await refreshAuth();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر حفظ بيانات المؤسسة');
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="min-h-screen bg-slate-100 flex items-center justify-center p-4">
      <div className="w-full max-w-2xl bg-white rounded-3xl shadow-xl border border-slate-200 overflow-hidden">
        <div className="bg-[#1B365D] text-white p-6 flex items-center justify-between">
          <div className="flex items-center gap-3">
            <div className="w-11 h-11 rounded-2xl bg-teal-500/20 border border-teal-400/40 flex items-center justify-center">
              <Building2 className="w-6 h-6 text-teal-300" />
            </div>
            <div>
              <h1 className="text-xl font-extrabold">إكمال ملف بيانات المؤسسة (إلزامي قبل البدء)</h1>
              <p className="text-xs text-slate-300 mt-0.5">
                اسم مستخدم المؤسسة: <strong className="font-mono text-teal-300">{tenantUsername}</strong> • قاعدة محلية مستقلة
              </p>
            </div>
          </div>
          <button
            type="button"
            onClick={logout}
            className="p-2 rounded-xl bg-white/10 hover:bg-rose-500/30 text-white cursor-pointer"
            title="تسجيل الخروج"
          >
            <LogOut className="w-4 h-4" />
          </button>
        </div>

        <div className="p-6 lg:p-8">
          {user?.role !== 'ADMIN' ? (
            <div className="p-6 rounded-2xl bg-amber-50 border border-amber-200 text-amber-900 flex items-start gap-3">
              <ShieldAlert className="w-6 h-6 text-amber-600 shrink-0 mt-0.5" />
              <div>
                <div className="font-bold">بانتظار إكمال إعداد المؤسسة</div>
                <p className="text-sm mt-1">
                  لم يُكمل مدير النظام في هذه المؤسسة ملف البيانات الأساسي بعد. يرجى إبلاغ مسؤول المؤسسة لإتمام الإعداد الأولي.
                </p>
              </div>
            </div>
          ) : (
            <form onSubmit={handleSubmit} className="space-y-4">
              {error && (
                <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">
                  {error}
                </div>
              )}

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div className="sm:col-span-2">
                  <label className="block text-xs font-bold text-slate-700 mb-1">الاسم الرسمي للمدرسة أو المعهد *</label>
                  <input
                    type="text"
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    required
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">تصنيف المؤسسة *</label>
                  <select
                    value={institutionType}
                    onChange={(e) => setInstitutionType(e.target.value as InstitutionType)}
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm bg-white"
                  >
                    <option value="SCHOOL">مدرسة (مراحل ← صفوف ← شعب)</option>
                    <option value="INSTITUTE">معهد تدريبي / لغات (برامج ← مستويات ← مجموعات)</option>
                  </select>
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">العام الدراسي / التدريبي *</label>
                  <input
                    type="text"
                    value={academicYear}
                    onChange={(e) => setAcademicYear(e.target.value)}
                    required
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">اسم مدير / قائد المؤسسة *</label>
                  <input
                    type="text"
                    value={directorName}
                    onChange={(e) => setDirectorName(e.target.value)}
                    required
                    placeholder="مثال: أ. عبد الله السالم"
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">رقم الهاتف الرسمي *</label>
                  <input
                    type="text"
                    value={phone}
                    onChange={(e) => setPhone(e.target.value)}
                    required
                    placeholder="05XXXXXXXX"
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">المدينة *</label>
                  <input
                    type="text"
                    value={city}
                    onChange={(e) => setCity(e.target.value)}
                    required
                    placeholder="الرياض / جدة / ..."
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">العنوان *</label>
                  <input
                    type="text"
                    value={address}
                    onChange={(e) => setAddress(e.target.value)}
                    required
                    placeholder="الحي — الشارع"
                    className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm"
                  />
                </div>
              </div>

              <label className="flex items-center gap-2.5 p-3.5 rounded-xl bg-slate-50 border border-slate-200 cursor-pointer">
                <input
                  type="checkbox"
                  checked={enableStudentPortal}
                  onChange={(e) => setEnableStudentPortal(e.target.checked)}
                  className="w-4 h-4 accent-[#1B365D]"
                />
                <span className="text-sm font-semibold text-slate-700">
                  تفعيل بوابة (الطالب / ولي الأمر) الاختيارية لاستعراض نتائج الطلاب للقراءة فقط
                </span>
              </label>

              <button
                type="submit"
                disabled={saving}
                className="w-full inline-flex items-center justify-center gap-2 bg-teal-600 hover:bg-teal-700 text-white font-extrabold py-3.5 rounded-xl shadow-sm transition cursor-pointer"
              >
                <CheckCircle2 className="w-5 h-5" />
                <span>{saving ? 'جاري حفظ الملف...' : 'اعتماد ملف المؤسسة والدخول إلى لوحة التحكم'}</span>
              </button>
            </form>
          )}
        </div>
      </div>
    </div>
  );
};
