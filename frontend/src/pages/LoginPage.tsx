import React, { useEffect, useState } from 'react';
import { Building2, Lock, User, GraduationCap, ShieldCheck, CheckCircle2, PlusCircle } from 'lucide-react';
import { useAuth } from '../context/AuthContext';
import { apiFetch } from '../api/client';
import { InstitutionType, TenantPublicInfo } from '../types';

export const LoginPage: React.FC = () => {
  const { login, registerInstitution } = useAuth();
  const [tab, setTab] = useState<'login' | 'register'>('login');
  const [tenants, setTenants] = useState<TenantPublicInfo[]>([]);

  // Login fields (NO email — unique institution username + user username!)
  const [instUsername, setInstUsername] = useState('alamal');
  const [username, setUsername] = useState('admin');
  const [password, setPassword] = useState('admin123');

  // Register new institution fields
  const [regInstUser, setRegInstUser] = useState('');
  const [regDisplayName, setRegDisplayName] = useState('');
  const [regType, setRegType] = useState<InstitutionType>('SCHOOL');
  const [regAdminName, setRegAdminName] = useState('');
  const [regPassword, setRegPassword] = useState('');

  const [error, setError] = useState('');
  const [submitting, setSubmitting] = useState(false);

  useEffect(() => {
    apiFetch<TenantPublicInfo[]>('/api/tenants/public')
      .then((list) => setTenants(list))
      .catch(() => {});
  }, []);

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setSubmitting(true);
    try {
      await login(instUsername, username, password);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تسجيل الدخول');
    } finally {
      setSubmitting(false);
    }
  };

  const handleRegister = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setSubmitting(true);
    try {
      await registerInstitution({
        institution_username: regInstUser,
        display_name: regDisplayName,
        institution_type: regType,
        admin_full_name: regAdminName,
        admin_password: regPassword,
      });
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تسجيل المؤسسة');
    } finally {
      setSubmitting(false);
    }
  };

  const quickFill = (inst: string, u: string, p: string) => {
    setTab('login');
    setInstUsername(inst);
    setUsername(u);
    setPassword(p);
    setError('');
  };

  return (
    <div className="min-h-screen bg-gradient-to-bl from-[#1B365D] via-[#13294B] to-slate-900 flex items-center justify-center p-4">
      <div className="w-full max-w-5xl grid grid-cols-1 lg:grid-cols-2 bg-white rounded-3xl shadow-2xl overflow-hidden border border-white/10">
        {/* Right brand panel */}
        <div className="bg-[#1B365D] text-white p-8 lg:p-10 flex flex-col justify-between">
          <div>
            <div className="inline-flex items-center gap-2 bg-teal-500/20 border border-teal-400/40 text-teal-200 px-3.5 py-1.5 rounded-full text-xs font-bold mb-6">
              <GraduationCap className="w-4 h-4" />
              <span>SEAS v2.0 — Multi-Tenant Local-DB</span>
            </div>
            <h1 className="text-3xl font-extrabold leading-snug mb-3">
              نظام أتمتة الاختبارات الذكي للمعاهد والمدارس
            </h1>
            <p className="text-slate-300 text-sm leading-relaxed">
              منصة متعددة المؤسسات بقاعدة بيانات محلية مستقلة لكل جهة، وتحكم ديناميكي كامل في الصلاحيات، وهيكل اختبار من فقرتين (صح/خطأ + اختيار من متعدد 1-4) مع تصحيح بصري OMR.
            </p>
          </div>

          <div className="space-y-3 mt-8">
            {[
              'تعدد المؤسسات: اسم مستخدم فريد وقاعدة بيانات محلية معزولة لكل مؤسسة',
              'تحكم ديناميكي مطلق لمدير المؤسسة في المستخدمين والربط العلائقي والصلاحيات',
              'هيكل فقرتين: (صح/خطأ) و (اختيار 1، 2، 3، 4) بتوزيع تلقائي أو يدوي للدرجات',
              'جاهزية تامة للربط والمزامنة مع أي سيرفر خارجي مستقبلاً',
            ].map((item) => (
              <div key={item} className="flex items-start gap-2.5 text-sm text-slate-200">
                <CheckCircle2 className="w-4 h-4 text-teal-400 shrink-0 mt-0.5" />
                <span>{item}</span>
              </div>
            ))}
          </div>
        </div>

        {/* Left form panel */}
        <div className="p-7 lg:p-9 flex flex-col justify-center">
          {/* Switcher tabs */}
          <div className="flex gap-2 bg-slate-100 p-1 rounded-xl mb-5">
            <button
              type="button"
              onClick={() => {
                setTab('login');
                setError('');
              }}
              className={`flex-1 py-2 rounded-lg text-sm font-bold transition cursor-pointer ${
                tab === 'login' ? 'bg-[#1B365D] text-white shadow-xs' : 'text-slate-600'
              }`}
            >
              تسجيل الدخول
            </button>
            <button
              type="button"
              onClick={() => {
                setTab('register');
                setError('');
              }}
              className={`flex-1 inline-flex items-center justify-center gap-1.5 py-2 rounded-lg text-sm font-bold transition cursor-pointer ${
                tab === 'register' ? 'bg-teal-600 text-white shadow-xs' : 'text-slate-600'
              }`}
            >
              <PlusCircle className="w-4 h-4" />
              <span>تسجيل مؤسسة جديدة</span>
            </button>
          </div>

          {error && (
            <div className="mb-4 p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">
              {error}
            </div>
          )}

          {tab === 'login' ? (
            <form onSubmit={handleLogin} className="space-y-3.5">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">
                  اسم مستخدم المؤسسة (فريد — بدون بريد إلكتروني)
                </label>
                <div className="relative">
                  <Building2 className="w-4 h-4 text-slate-400 absolute right-3.5 top-3" />
                  <input
                    type="text"
                    value={instUsername}
                    onChange={(e) => setInstUsername(e.target.value)}
                    required
                    dir="ltr"
                    list="tenants-datalist"
                    className="w-full pr-10 pl-3.5 py-2.5 rounded-xl border border-slate-300 focus:border-[#1B365D] outline-none text-sm font-mono text-right"
                    placeholder="مثال: alamal أو noor_inst"
                  />
                  <datalist id="tenants-datalist">
                    {tenants.map((t) => (
                      <option key={t.institution_username} value={t.institution_username}>
                        {t.display_name}
                      </option>
                    ))}
                  </datalist>
                </div>
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">
                  اسم المستخدم داخل المؤسسة (اتركه كاسم المؤسسة لدخول المدير)
                </label>
                <div className="relative">
                  <User className="w-4 h-4 text-slate-400 absolute right-3.5 top-3" />
                  <input
                    type="text"
                    value={username}
                    onChange={(e) => setUsername(e.target.value)}
                    dir="ltr"
                    className="w-full pr-10 pl-3.5 py-2.5 rounded-xl border border-slate-300 focus:border-[#1B365D] outline-none text-sm font-mono text-right"
                    placeholder="admin / teacher / grader / 2026001"
                  />
                </div>
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">كلمة المرور</label>
                <div className="relative">
                  <Lock className="w-4 h-4 text-slate-400 absolute right-3.5 top-3" />
                  <input
                    type="password"
                    value={password}
                    onChange={(e) => setPassword(e.target.value)}
                    required
                    className="w-full pr-10 pl-3.5 py-2.5 rounded-xl border border-slate-300 focus:border-[#1B365D] outline-none text-sm"
                    placeholder="••••••••"
                  />
                </div>
              </div>

              <button
                type="submit"
                disabled={submitting}
                className="w-full bg-[#1B365D] hover:bg-[#142a4a] disabled:opacity-60 text-white font-bold py-3 rounded-xl shadow-sm transition cursor-pointer"
              >
                {submitting ? 'جاري التحقق من قاعدة المؤسسة...' : 'دخول إلى النظام'}
              </button>

              {/* Quick Demo Multi-Tenant & Role Buttons */}
              <div className="pt-4 border-t border-slate-200 space-y-2">
                <div className="flex items-center gap-1.5 text-xs font-bold text-slate-500">
                  <ShieldCheck className="w-4 h-4 text-teal-600" />
                  <span>حسابات تجربة جاهزة (مؤسستان مستقلتان + 4 أدوار):</span>
                </div>
                <div className="grid grid-cols-2 sm:grid-cols-4 gap-1.5">
                  <button
                    type="button"
                    onClick={() => quickFill('alamal', 'admin', 'admin123')}
                    className="text-[11px] px-2 py-1.5 rounded-lg bg-slate-100 hover:bg-slate-200 text-slate-800 font-bold cursor-pointer"
                  >
                    مدير (الأمل)
                  </button>
                  <button
                    type="button"
                    onClick={() => quickFill('alamal', 'teacher', 'teacher123')}
                    className="text-[11px] px-2 py-1.5 rounded-lg bg-teal-50 hover:bg-teal-100 text-teal-800 font-bold cursor-pointer"
                  >
                    معلم (الأمل)
                  </button>
                  <button
                    type="button"
                    onClick={() => quickFill('alamal', 'grader', 'grader123')}
                    className="text-[11px] px-2 py-1.5 rounded-lg bg-amber-50 hover:bg-amber-100 text-amber-800 font-bold cursor-pointer"
                  >
                    مصحح (تصوير)
                  </button>
                  <button
                    type="button"
                    onClick={() => quickFill('alamal', '2026001', '1234')}
                    className="text-[11px] px-2 py-1.5 rounded-lg bg-indigo-50 hover:bg-indigo-100 text-indigo-800 font-bold cursor-pointer"
                  >
                    طالب / ولي أمر
                  </button>
                </div>
                <button
                  type="button"
                  onClick={() => quickFill('noor_inst', 'noor_inst', 'admin123')}
                  className="w-full text-xs px-3 py-2 rounded-lg bg-emerald-50 hover:bg-emerald-100 border border-emerald-200 text-emerald-900 font-bold cursor-pointer"
                >
                  تجربة مؤسسة ثانية جديدة (معهد النور — noor_inst) لشاشة إكمال البيانات الإلزامي
                </button>
              </div>
            </form>
          ) : (
            <form onSubmit={handleRegister} className="space-y-3">
              <div className="p-3 rounded-xl bg-teal-50 border border-teal-200 text-xs text-teal-900">
                سيُنشئ النظام تلقائياً <strong>قاعدة بيانات محلية مستقلة</strong> خاصة بهذه المؤسسة ويُلزمك بإكمال ملف بياناتها عند الدخول.
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-bold mb-1">اسم مستخدم المؤسسة (إنجليزي فريد)</label>
                  <input
                    type="text"
                    dir="ltr"
                    value={regInstUser}
                    onChange={(e) => setRegInstUser(e.target.value)}
                    required
                    placeholder="school_2026"
                    className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm font-mono"
                  />
                </div>
                <div>
                  <label className="block text-xs font-bold mb-1">نوع الجهة</label>
                  <select
                    value={regType}
                    onChange={(e) => setRegType(e.target.value as InstitutionType)}
                    className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white"
                  >
                    <option value="SCHOOL">مدرسة</option>
                    <option value="INSTITUTE">معهد تدريبي / لغات</option>
                  </select>
                </div>
              </div>
              <div>
                <label className="block text-xs font-bold mb-1">اسم المؤسسة التعليمي</label>
                <input
                  type="text"
                  value={regDisplayName}
                  onChange={(e) => setRegDisplayName(e.target.value)}
                  required
                  placeholder="مثال: مدارس الرواد الأهلية"
                  className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm"
                />
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-bold mb-1">اسم مسؤول النظام</label>
                  <input
                    type="text"
                    value={regAdminName}
                    onChange={(e) => setRegAdminName(e.target.value)}
                    required
                    placeholder="أ. محمد العلي"
                    className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm"
                  />
                </div>
                <div>
                  <label className="block text-xs font-bold mb-1">كلمة مرور الإدارة</label>
                  <input
                    type="password"
                    value={regPassword}
                    onChange={(e) => setRegPassword(e.target.value)}
                    required
                    minLength={4}
                    placeholder="••••••"
                    className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm"
                  />
                </div>
              </div>
              <button
                type="submit"
                disabled={submitting}
                className="w-full bg-teal-600 hover:bg-teal-700 text-white font-bold py-3 rounded-xl transition cursor-pointer"
              >
                {submitting ? 'جاري إنشاء القاعدة المحلية...' : 'إنشاء المؤسسة وبدء الإعداد'}
              </button>
            </form>
          )}
        </div>
      </div>
    </div>
  );
};
