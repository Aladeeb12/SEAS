import React, { useEffect, useState } from 'react';
import { UserPlus, Trash2, Shield, KeyRound, Sliders } from 'lucide-react';
import { apiFetch } from '../api/client';
import { PermissionDef, Student, User, UserRole } from '../types';
import { Modal } from '../components/Modal';

const ROLE_BADGE: Record<UserRole, { label: string; cls: string }> = {
  ADMIN: { label: 'مدير المؤسسة', cls: 'bg-indigo-50 text-indigo-800 border-indigo-200' },
  TEACHER: { label: 'معلم / مدرس', cls: 'bg-teal-50 text-teal-800 border-teal-200' },
  GRADER: { label: 'مصحح (تصوير ورفع فقط)', cls: 'bg-amber-50 text-amber-800 border-amber-200' },
  STUDENT_PARENT: { label: 'طالب / ولي أمر (قراءة فقط)', cls: 'bg-blue-50 text-blue-800 border-blue-200' },
};

/**
 * Full Dynamic Fine-Grained RBAC Control (Req 3):
 * Admin creates accounts, sets/resets passwords, and dynamically toggles ANY permission ON/OFF per user.
 */
export const UsersPage: React.FC = () => {
  const [users, setUsers] = useState<User[]>([]);
  const [students, setStudents] = useState<Student[]>([]);
  const [catalog, setCatalog] = useState<PermissionDef[]>([]);
  const [roleDefaults, setRoleDefaults] = useState<Record<string, Record<string, boolean>>>({});

  const [showAdd, setShowAdd] = useState(false);
  const [permModalUser, setPermModalUser] = useState<User | null>(null);
  const [pwdModalUser, setPwdModalUser] = useState<User | null>(null);

  const [fullName, setFullName] = useState('');
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [role, setRole] = useState<UserRole>('TEACHER');
  const [linkedStudentId, setLinkedStudentId] = useState('');
  const [customPerms, setCustomPerms] = useState<Record<string, boolean>>({});

  const [editPerms, setEditPerms] = useState<Record<string, boolean>>({});
  const [newPassword, setNewPassword] = useState('');
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');

  const loadAll = async () => {
    const [uList, catRes, stList] = await Promise.all([
      apiFetch<User[]>('/api/users'),
      apiFetch<{ permissions: PermissionDef[]; role_defaults: Record<string, Record<string, boolean>> }>('/api/permissions/catalog'),
      apiFetch<Student[]>('/api/students').catch(() => [] as Student[]),
    ]);
    setUsers(uList);
    setCatalog(catRes.permissions);
    setRoleDefaults(catRes.role_defaults);
    setStudents(stList);
    if (stList.length > 0 && !linkedStudentId) setLinkedStudentId(stList[0].id);
  };

  useEffect(() => {
    loadAll().catch((e) => setError(e.message));
  }, []);

  const handleOpenAdd = () => {
    setRole('TEACHER');
    setCustomPerms({ ...(roleDefaults['TEACHER'] || {}) });
    setShowAdd(true);
  };

  const handleRoleSelect = (r: UserRole) => {
    setRole(r);
    setCustomPerms({ ...(roleDefaults[r] || {}) });
  };

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setNotice('');
    try {
      await apiFetch('/api/users', {
        method: 'POST',
        body: JSON.stringify({
          full_name: fullName,
          username,
          password,
          role,
          permissions: role === 'ADMIN' ? undefined : customPerms,
          linked_student_id: role === 'STUDENT_PARENT' ? linkedStudentId : null,
        }),
      });
      setFullName('');
      setUsername('');
      setPassword('');
      setShowAdd(false);
      setNotice('تم إنشاء الحساب وتخصيص صلاحياته بنجاح.');
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إنشاء الحساب');
    }
  };

  const handleSavePermissions = async () => {
    if (!permModalUser) return;
    setError('');
    setNotice('');
    try {
      await apiFetch(`/api/users/${permModalUser.id}`, {
        method: 'PATCH',
        body: JSON.stringify({ permissions: editPerms }),
      });
      setPermModalUser(null);
      setNotice(`تم تحديث صلاحيات (${permModalUser.full_name}) فوراً.`);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر حفظ الصلاحيات');
    }
  };

  const handleResetPassword = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!pwdModalUser) return;
    setError('');
    try {
      await apiFetch(`/api/users/${pwdModalUser.id}`, {
        method: 'PATCH',
        body: JSON.stringify({ password: newPassword }),
      });
      setNewPassword('');
      setPwdModalUser(null);
      setNotice(`تم تحديث كلمة مرور (${pwdModalUser.full_name}) بنجاح.`);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تحديث كلمة المرور');
    }
  };

  const handleToggleActive = async (u: User) => {
    try {
      await apiFetch(`/api/users/${u.id}`, {
        method: 'PATCH',
        body: JSON.stringify({ is_active: !u.is_active }),
      });
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر التحديث');
    }
  };

  const handleDelete = async (id: string) => {
    if (!confirm('هل تريد حذف حساب المستخدم؟')) return;
    try {
      await apiFetch(`/api/users/${id}`, { method: 'DELETE' });
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر الحذف');
    }
  };

  return (
    <div className="space-y-5">
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">إدارة المستخدمين والصلاحيات الديناميكية (RBAC)</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            تحكم مطلق لمدير المؤسسة في إنشاء الحسابات وتعيين كلمات المرور ومنح أو حجب أي صلاحية لأي مستخدم بشكل فوري.
          </p>
        </div>

        <button
          type="button"
          onClick={handleOpenAdd}
          className="inline-flex items-center gap-2 px-4 py-2.5 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-bold cursor-pointer"
        >
          <UserPlus className="w-4 h-4" />
          <span>إنشاء مستخدم جديد</span>
        </button>
      </div>

      {notice && <div className="p-3 rounded-xl bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm font-bold">{notice}</div>}
      {error && <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
        <div className="overflow-x-auto">
          <table className="w-full text-sm text-right">
            <thead className="bg-[#1B365D] text-white">
              <tr>
                <th className="px-4 py-3">الاسم الكامل</th>
                <th className="px-4 py-3">اسم المستخدم</th>
                <th className="px-4 py-3">الدور</th>
                <th className="px-4 py-3">الصلاحيات المفعّلة</th>
                <th className="px-4 py-3 text-center">الحالة</th>
                <th className="px-4 py-3 text-center">تحكم المدير</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100">
              {users.map((u) => {
                const badge = ROLE_BADGE[u.role] || ROLE_BADGE.TEACHER;
                const enabledCount = Object.values(u.permissions || {}).filter(Boolean).length;
                return (
                  <tr key={u.id} className="hover:bg-slate-50">
                    <td className="px-4 py-3 font-bold text-slate-800">
                      {u.full_name}
                      {u.linked_student_name && (
                        <div className="text-[11px] text-blue-700 font-normal">مرتبط بالطالب: {u.linked_student_name}</div>
                      )}
                    </td>
                    <td className="px-4 py-3 font-mono text-xs text-slate-600">{u.username}</td>
                    <td className="px-4 py-3">
                      <span className={`inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full border text-xs font-bold ${badge.cls}`}>
                        <Shield className="w-3 h-3" />
                        {badge.label}
                      </span>
                    </td>
                    <td className="px-4 py-3 text-xs text-slate-600">
                      {u.role === 'ADMIN' ? (
                        <span className="font-bold text-indigo-700">جميع الصلاحيات (مطلقة)</span>
                      ) : (
                        <span>{enabledCount} / {catalog.length} صلاحية مفعّلة</span>
                      )}
                    </td>
                    <td className="px-4 py-3 text-center">
                      <button
                        type="button"
                        onClick={() => handleToggleActive(u)}
                        className={`px-3 py-1 rounded-full text-xs font-bold cursor-pointer ${
                          u.is_active ? 'bg-emerald-100 text-emerald-800' : 'bg-slate-200 text-slate-600'
                        }`}
                      >
                        {u.is_active ? 'نشط' : 'معطّل'}
                      </button>
                    </td>
                    <td className="px-4 py-3">
                      <div className="flex items-center justify-center gap-1.5">
                        {u.role !== 'ADMIN' && (
                          <button
                            type="button"
                            onClick={() => {
                              setPermModalUser(u);
                              setEditPerms({ ...(u.permissions || {}) });
                            }}
                            className="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-teal-50 hover:bg-teal-100 text-teal-800 border border-teal-200 text-xs font-bold cursor-pointer"
                          >
                            <Sliders className="w-3.5 h-3.5" />
                            <span>الصلاحيات</span>
                          </button>
                        )}
                        <button
                          type="button"
                          onClick={() => {
                            setPwdModalUser(u);
                            setNewPassword('');
                          }}
                          className="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-slate-100 hover:bg-slate-200 text-slate-700 text-xs font-bold cursor-pointer"
                          title="تغيير كلمة المرور"
                        >
                          <KeyRound className="w-3.5 h-3.5" />
                        </button>
                        <button
                          type="button"
                          onClick={() => handleDelete(u.id)}
                          className="p-1.5 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-lg cursor-pointer"
                        >
                          <Trash2 className="w-4 h-4" />
                        </button>
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </div>

      {/* Create User Modal with Dynamic Permission Toggles */}
      <Modal open={showAdd} title="إنشاء حساب مستخدم جديد وتخصيص صلاحياته" onClose={() => setShowAdd(false)} maxWidthClass="max-w-2xl">
        <form onSubmit={handleCreate} className="space-y-4">
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
            <div>
              <label className="block text-xs font-bold mb-1">الاسم الكامل *</label>
              <input type="text" value={fullName} onChange={(e) => setFullName(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm" />
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">الدور الأساسي *</label>
              <select value={role} onChange={(e) => handleRoleSelect(e.target.value as UserRole)} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                <option value="TEACHER">معلم / مدرس</option>
                <option value="GRADER">مصحح (تصوير ورفع أوراق الإجابة فقط)</option>
                <option value="STUDENT_PARENT">طالب / ولي أمر (قراءة فقط للنتائج)</option>
                <option value="ADMIN">مدير النظام في المؤسسة</option>
              </select>
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">اسم المستخدم (بدون بريد إلكتروني) *</label>
              <input type="text" dir="ltr" value={username} onChange={(e) => setUsername(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm font-mono" />
            </div>
            <div>
              <label className="block text-xs font-bold mb-1">كلمة المرور *</label>
              <input type="password" value={password} onChange={(e) => setPassword(e.target.value)} required minLength={4} className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm" />
            </div>
          </div>

          {role === 'STUDENT_PARENT' && (
            <div>
              <label className="block text-xs font-bold mb-1">ربط الحساب بالطالب *</label>
              <select value={linkedStudentId} onChange={(e) => setLinkedStudentId(e.target.value)} required className="w-full px-3 py-2 rounded-xl border border-slate-300 text-sm bg-white">
                {students.map((st) => (
                  <option key={st.id} value={st.id}>
                    {st.full_name} ({st.student_code})
                  </option>
                ))}
              </select>
            </div>
          )}

          {role !== 'ADMIN' && (
            <div className="bg-slate-50 border border-slate-200 rounded-xl p-3.5 space-y-2">
              <div className="text-xs font-extrabold text-[#1B365D]">تخصيص الصلاحيات الدقيقة لهذا المستخدم:</div>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                {catalog.map((p) => (
                  <label key={p.key} className="flex items-center gap-2 text-xs font-semibold text-slate-700 cursor-pointer">
                    <input
                      type="checkbox"
                      checked={Boolean(customPerms[p.key])}
                      onChange={(e) => setCustomPerms((prev) => ({ ...prev, [p.key]: e.target.checked }))}
                      className="w-4 h-4 accent-[#1B365D]"
                    />
                    <span>{p.label}</span>
                  </label>
                ))}
              </div>
            </div>
          )}

          <div className="flex justify-end gap-2 pt-2">
            <button type="button" onClick={() => setShowAdd(false)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إلغاء</button>
            <button type="submit" className="px-5 py-2 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer">إنشاء الحساب</button>
          </div>
        </form>
      </Modal>

      {/* Edit Dynamic Permissions Modal */}
      <Modal
        open={Boolean(permModalUser)}
        title={`التحكم الدقيق في صلاحيات: ${permModalUser?.full_name || ''}`}
        onClose={() => setPermModalUser(null)}
        maxWidthClass="max-w-xl"
      >
        <div className="space-y-4">
          <p className="text-xs text-slate-500">
            يمكنك منح أو حجب أي ميزة بشكل ديناميكي؛ ينعكس التغيير فوراً في لوحة التحكم وتطبيق الهاتف.
          </p>
          <div className="space-y-2 max-h-80 overflow-y-auto">
            {catalog.map((p) => (
              <label
                key={p.key}
                className={`flex items-center justify-between p-3 rounded-xl border cursor-pointer transition ${
                  editPerms[p.key] ? 'bg-teal-50/70 border-teal-300' : 'bg-slate-50 border-slate-200'
                }`}
              >
                <span className="text-sm font-bold text-slate-800">{p.label}</span>
                <input
                  type="checkbox"
                  checked={Boolean(editPerms[p.key])}
                  onChange={(e) => setEditPerms((prev) => ({ ...prev, [p.key]: e.target.checked }))}
                  className="w-5 h-5 accent-teal-600"
                />
              </label>
            ))}
          </div>
          <div className="flex justify-end gap-2">
            <button type="button" onClick={() => setPermModalUser(null)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إلغاء</button>
            <button type="button" onClick={handleSavePermissions} className="px-5 py-2 rounded-xl bg-teal-600 text-white text-sm font-bold cursor-pointer">
              حفظ الصلاحيات فوراً
            </button>
          </div>
        </div>
      </Modal>

      {/* Reset Password Modal */}
      <Modal
        open={Boolean(pwdModalUser)}
        title={`تعيين كلمة مرور جديدة: ${pwdModalUser?.full_name || ''}`}
        onClose={() => setPwdModalUser(null)}
      >
        <form onSubmit={handleResetPassword} className="space-y-4">
          <div>
            <label className="block text-sm font-semibold mb-1">كلمة المرور الجديدة</label>
            <input type="password" value={newPassword} onChange={(e) => setNewPassword(e.target.value)} required minLength={4} className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm" />
          </div>
          <div className="flex justify-end gap-2">
            <button type="button" onClick={() => setPwdModalUser(null)} className="px-4 py-2 rounded-xl border border-slate-300 text-sm font-semibold cursor-pointer">إلغاء</button>
            <button type="submit" className="px-5 py-2 rounded-xl bg-[#1B365D] text-white text-sm font-bold cursor-pointer">حفظ كلمة المرور</button>
          </div>
        </form>
      </Modal>
    </div>
  );
};
