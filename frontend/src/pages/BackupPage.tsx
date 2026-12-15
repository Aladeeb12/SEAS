import React, { useEffect, useState } from 'react';
import { DatabaseBackup, Download, RotateCcw, Plus, ShieldCheck, CloudUpload, Save, FileJson } from 'lucide-react';
import { apiFetch, downloadProtectedFile } from '../api/client';
import { BackupEntry } from '../types';

interface SyncStatus {
  tenant_username: string;
  local_db_file: string;
  external_sync_url: string;
  external_sync_enabled: boolean;
  has_api_key: boolean;
  last_external_sync_at?: string | null;
  pending_outbox_count: number;
  pushed_outbox_count: number;
}

/**
 * Tenant-Isolated Local SQLite Backup/Restore + Future External Server Sync Layer (Req 6).
 */
export const BackupPage: React.FC = () => {
  const [backups, setBackups] = useState<BackupEntry[]>([]);
  const [syncStatus, setSyncStatus] = useState<SyncStatus | null>(null);
  const [syncUrl, setSyncUrl] = useState('');
  const [syncKey, setSyncKey] = useState('');
  const [syncEnabled, setSyncEnabled] = useState(false);

  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');

  const loadAll = async () => {
    const [bRes, sRes] = await Promise.all([
      apiFetch<{ backups: BackupEntry[] }>('/api/backups'),
      apiFetch<SyncStatus>('/api/external-sync/status'),
    ]);
    setBackups(bRes.backups);
    setSyncStatus(sRes);
    setSyncUrl(sRes.external_sync_url || '');
    setSyncEnabled(sRes.external_sync_enabled);
  };

  useEffect(() => {
    loadAll().catch((e) => setError(e.message));
  }, []);

  const handleCreate = async () => {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      await apiFetch('/api/backups', { method: 'POST' });
      setNotice('تم إنشاء نسخة احتياطية آمنة لقاعدة بيانات مؤسستك المحلية.');
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر إنشاء النسخة الاحتياطية');
    } finally {
      setBusy(false);
    }
  };

  const handleRestore = async (filename: string) => {
    if (!confirm(`هل أنت متأكد من استعادة النسخة (${filename})؟`)) return;
    setBusy(true);
    setError('');
    setNotice('');
    try {
      const res = await apiFetch<{ message: string }>(`/api/backups/${filename}/restore`, { method: 'POST' });
      setNotice(res.message);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذرت الاستعادة');
    } finally {
      setBusy(false);
    }
  };

  const handleSaveSyncConfig = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setNotice('');
    try {
      const res = await apiFetch<{ message: string }>('/api/external-sync/config', {
        method: 'PUT',
        body: JSON.stringify({
          external_sync_url: syncUrl,
          external_sync_api_key: syncKey || undefined,
          external_sync_enabled: syncEnabled,
        }),
      });
      setNotice(res.message);
      setSyncKey('');
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر حفظ إعدادات المزامنة');
    }
  };

  const handlePushSync = async () => {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      const res = await apiFetch<{ message: string }>('/api/external-sync/push', { method: 'POST' });
      setNotice(res.message);
      await loadAll();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذرت المزامنة الخارجية');
    } finally {
      setBusy(false);
    }
  };

  const formatSize = (bytes: number) =>
    bytes < 1024 ? `${bytes} B` : bytes < 1024 * 1024 ? `${(bytes / 1024).toFixed(1)} KB` : `${(bytes / (1024 * 1024)).toFixed(2)} MB`;

  return (
    <div className="space-y-6">
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">القاعدة المحلية، النسخ الاحتياطي، والمزامنة الخارجية</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            تعمل مؤسستك على قاعدة بيانات محلية معزولة بالكامل (<span className="font-mono font-bold">{syncStatus?.local_db_file}</span>) وجاهزة للربط مع أي سيرفر خارجي مستقبلاً.
          </p>
        </div>

        <button
          type="button"
          onClick={handleCreate}
          disabled={busy}
          className="inline-flex items-center gap-2 px-4 py-2.5 rounded-xl bg-teal-600 hover:bg-teal-700 disabled:opacity-60 text-white text-sm font-bold cursor-pointer"
        >
          <Plus className="w-4 h-4" />
          <span>إنشاء نسخة احتياطية الآن</span>
        </button>
      </div>

      {notice && <div className="p-3.5 rounded-xl bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm font-bold">{notice}</div>}
      {error && <div className="p-3.5 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">{error}</div>}

      {/* External Server Sync Readiness Card (Req 6) */}
      <form onSubmit={handleSaveSyncConfig} className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex items-center gap-2 font-extrabold text-[#1B365D]">
            <CloudUpload className="w-5 h-5 text-teal-600" />
            <span>طبقة الجاهزية للربط والمزامنة مع سيرفر خارجي (Provider-Agnostic)</span>
          </div>
          <div className="flex items-center gap-2 text-xs">
            <span className="px-2.5 py-1 rounded-full bg-amber-50 text-amber-800 font-bold border border-amber-200">
              سجلات معلّقة للمزامنة: {syncStatus?.pending_outbox_count ?? 0}
            </span>
            <span className="px-2.5 py-1 rounded-full bg-emerald-50 text-emerald-800 font-bold border border-emerald-200">
              متزامن: {syncStatus?.pushed_outbox_count ?? 0}
            </span>
          </div>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
          <div>
            <label className="block text-xs font-bold text-slate-600 mb-1">رابط السيرفر الخارجي (REST API URL مستقبلاً)</label>
            <input
              type="url"
              dir="ltr"
              value={syncUrl}
              onChange={(e) => setSyncUrl(e.target.value)}
              placeholder="https://your-future-server.com/api/seas/sync"
              className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm font-mono"
            />
          </div>
          <div>
            <label className="block text-xs font-bold text-slate-600 mb-1">مفتاح الربط / API Key (اختياري)</label>
            <input
              type="password"
              dir="ltr"
              value={syncKey}
              onChange={(e) => setSyncKey(e.target.value)}
              placeholder={syncStatus?.has_api_key ? '•••••••• (محفوظ)' : 'أدخل مفتاح الربط عند توفر السيرفر'}
              className="w-full px-3.5 py-2.5 rounded-xl border border-slate-300 text-sm font-mono"
            />
          </div>
        </div>

        <div className="flex flex-wrap items-center justify-between gap-3 pt-1">
          <label className="inline-flex items-center gap-2 text-sm font-semibold text-slate-700 cursor-pointer">
            <input type="checkbox" checked={syncEnabled} onChange={(e) => setSyncEnabled(e.target.checked)} className="w-4 h-4 accent-[#1B365D]" />
            <span>تفعيل المزامنة الخارجية عند توفر الرابط</span>
          </label>
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              onClick={() =>
                downloadProtectedFile(
                  '/api/external-sync/snapshot',
                  `seas_sync_snapshot_${syncStatus?.tenant_username || 'tenant'}.json`,
                  false
                )
              }
              className="inline-flex items-center gap-1.5 px-3.5 py-2 rounded-xl border border-slate-300 hover:bg-slate-50 text-xs font-bold cursor-pointer"
            >
              <FileJson className="w-4 h-4 text-indigo-600" />
              <span>تصدير لقطة مزامنة (JSON)</span>
            </button>
            <button type="submit" className="inline-flex items-center gap-1.5 px-4 py-2 rounded-xl bg-[#1B365D] text-white text-xs font-bold cursor-pointer">
              <Save className="w-4 h-4" />
              <span>حفظ الإعدادات</span>
            </button>
            <button
              type="button"
              disabled={busy || !syncUrl}
              onClick={handlePushSync}
              className="inline-flex items-center gap-1.5 px-4 py-2 rounded-xl bg-teal-600 disabled:opacity-50 text-white text-xs font-bold cursor-pointer"
            >
              <CloudUpload className="w-4 h-4" />
              <span>مزامنة الآن</span>
            </button>
          </div>
        </div>
      </form>

      {/* Local Backups Table */}
      <div className="bg-blue-50 border border-blue-200 rounded-2xl p-4 flex items-center gap-3 text-sm text-blue-900">
        <ShieldCheck className="w-6 h-6 text-blue-700 shrink-0" />
        <span>
          كل نسخة احتياطية معزولة تماماً لقاعدة بيانات مؤسستك المحلية فقط (<strong className="font-mono">{syncStatus?.local_db_file}</strong>).
        </span>
      </div>

      <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
        <table className="w-full text-sm text-right">
          <thead className="bg-[#1B365D] text-white">
            <tr>
              <th className="px-4 py-3">ملف النسخة الاحتياطية</th>
              <th className="px-4 py-3">الحجم</th>
              <th className="px-4 py-3">تاريخ الإنشاء</th>
              <th className="px-4 py-3 text-center">إجراءات</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-slate-100">
            {backups.map((b) => (
              <tr key={b.filename} className="hover:bg-slate-50">
                <td className="px-4 py-3 font-mono text-xs font-bold text-[#1B365D] flex items-center gap-2">
                  <DatabaseBackup className="w-4 h-4 text-teal-600" />
                  <span>{b.filename}</span>
                </td>
                <td className="px-4 py-3 text-slate-600">{formatSize(b.size_bytes)}</td>
                <td className="px-4 py-3 text-slate-600" dir="ltr">
                  {new Date(b.created_at).toLocaleString('ar-SA')}
                </td>
                <td className="px-4 py-3">
                  <div className="flex items-center justify-center gap-2">
                    <button
                      type="button"
                      onClick={() => downloadProtectedFile(`/api/backups/${b.filename}/download`, b.filename, false)}
                      className="inline-flex items-center gap-1 px-3 py-1.5 rounded-lg border border-slate-300 hover:bg-slate-100 text-xs font-bold cursor-pointer"
                    >
                      <Download className="w-3.5 h-3.5" />
                      <span>تحميل</span>
                    </button>
                    <button
                      type="button"
                      onClick={() => handleRestore(b.filename)}
                      disabled={busy}
                      className="inline-flex items-center gap-1 px-3 py-1.5 rounded-lg bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-bold cursor-pointer"
                    >
                      <RotateCcw className="w-3.5 h-3.5" />
                      <span>استعادة</span>
                    </button>
                  </div>
                </td>
              </tr>
            ))}
            {backups.length === 0 && (
              <tr>
                <td colSpan={4} className="px-4 py-8 text-center text-slate-500">
                  لا توجد نسخ احتياطية بعد. اضغط "إنشاء نسخة احتياطية الآن".
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
    </div>
  );
};
