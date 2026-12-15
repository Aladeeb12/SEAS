import React, { useEffect, useState } from 'react';
import {
  LayoutDashboard,
  Network,
  Users,
  UserCheck,
  BookOpenCheck,
  FilePlus2,
  Printer,
  ScanLine,
  BarChart3,
  DatabaseBackup,
  ShieldCheck,
  LogOut,
  Wifi,
  Smartphone,
  Download,
  GraduationCap,
} from 'lucide-react';
import { useAuth } from '../context/AuthContext';
import { Modal } from './Modal';
import { apiFetch } from '../api/client';

export type NavPage =
  | 'dashboard'
  | 'hierarchy'
  | 'teachers'
  | 'students'
  | 'questions'
  | 'create-exam'
  | 'exams'
  | 'omr-scanner'
  | 'reports'
  | 'student-portal'
  | 'backups'
  | 'users';

interface LayoutProps {
  activePage: NavPage;
  onNavigate: (page: NavPage) => void;
  institutionName?: string;
  children: React.ReactNode;
}

const ROLE_AR: Record<string, string> = {
  ADMIN: 'مدير المؤسسة',
  TEACHER: 'معلم / مدرس',
  GRADER: 'مصحح (تصوير ورفع)',
  STUDENT_PARENT: 'طالب / ولي أمر',
};

export const Layout: React.FC<LayoutProps> = ({
  activePage,
  onNavigate,
  institutionName,
  children,
}) => {
  const { user, tenantUsername, hasPerm, logout } = useAuth();
  const [showPhoneModal, setShowPhoneModal] = useState(false);
  const [lanIp, setLanIp] = useState('');
  const [deferredPrompt, setDeferredPrompt] = useState<Event & { prompt?: () => Promise<void> } | null>(null);

  useEffect(() => {
    apiFetch<{ lan_ip?: string }>('/api/health')
      .then((h) => {
        if (h.lan_ip) setLanIp(h.lan_ip);
      })
      .catch(() => {});

    const onBeforeInstall = (e: Event) => {
      e.preventDefault();
      setDeferredPrompt(e as Event & { prompt?: () => Promise<void> });
    };
    window.addEventListener('beforeinstallprompt', onBeforeInstall);
    return () => window.removeEventListener('beforeinstallprompt', onBeforeInstall);
  }, []);

  const handleInstallPwa = async () => {
    if (!deferredPrompt?.prompt) return;
    await deferredPrompt.prompt();
    setDeferredPrompt(null);
  };

  const lanUrl = lanIp ? `${window.location.protocol}//${lanIp}:${window.location.port || '8000'}` : window.location.origin;

  const navItems: {
    id: NavPage;
    label: string;
    icon: React.ComponentType<{ className?: string }>;
    perms?: string[];
    onlyRoles?: string[];
  }[] = [
    { id: 'student-portal', label: 'نتائج الطالب (عرض فقط)', icon: GraduationCap, onlyRoles: ['STUDENT_PARENT'] },
    { id: 'dashboard', label: 'لوحة المعلومات', icon: LayoutDashboard, onlyRoles: ['ADMIN', 'TEACHER'] },
    { id: 'hierarchy', label: 'الهيكل الأكاديمي والمواد', icon: Network, perms: ['manage_hierarchy'] },
    { id: 'teachers', label: 'المدرسون والربط العلائقي', icon: UserCheck, perms: ['manage_teachers'] },
    { id: 'students', label: 'إدارة الطلاب (Excel)', icon: Users, perms: ['manage_students'] },
    { id: 'questions', label: 'بنك الأسئلة (فقرتان)', icon: BookOpenCheck, perms: ['upload_questions'] },
    { id: 'create-exam', label: 'إنشاء اختبار جديد', icon: FilePlus2, perms: ['create_exams'] },
    { id: 'exams', label: 'الاختبارات وطباعة PDF + QR', icon: Printer, perms: ['create_exams'] },
    { id: 'omr-scanner', label: 'المسح والتصحيح الآلي (OMR)', icon: ScanLine, perms: ['scan_sheets'] },
    { id: 'reports', label: 'التقارير وتحليل الصعوبة', icon: BarChart3, perms: ['view_results'] },
    { id: 'backups', label: 'النسخ الاحتياطي والمزامنة', icon: DatabaseBackup, perms: ['manage_backups'] },
    { id: 'users', label: 'المستخدمون والصلاحيات', icon: ShieldCheck, perms: ['manage_users'] },
  ];

  const visibleNav = navItems.filter((item) => {
    if (!user) return false;
    if (item.onlyRoles && !item.onlyRoles.includes(user.role)) return false;
    if (user.role === 'STUDENT_PARENT') return item.id === 'student-portal';
    if (item.perms && !item.perms.some((p) => hasPerm(p))) return false;
    return true;
  });

  return (
    <div className="min-h-screen flex flex-col bg-slate-50">
      {/* Top Navy Bar matching Fig 3.9 */}
      <header className="bg-[#1B365D] text-white h-16 px-4 lg:px-6 flex items-center justify-between shadow-md sticky top-0 z-30">
        <div className="flex items-center gap-3">
          <div className="bg-teal-500 text-white font-extrabold text-sm px-3 py-1.5 rounded-xl tracking-wide shadow-xs">
            SEAS
          </div>
          <div>
            <h1 className="font-bold text-base leading-tight">
              نظام أتمتة الاختبارات الذكي للمعاهد والمدارس
            </h1>
            {institutionName && (
              <p className="text-xs text-slate-300 leading-tight">{institutionName}</p>
            )}
          </div>
        </div>

        <div className="flex items-center gap-2 sm:gap-3">
          {deferredPrompt && (
            <button
              type="button"
              onClick={handleInstallPwa}
              className="inline-flex items-center gap-1.5 bg-teal-500 hover:bg-teal-600 text-white px-3 py-1.5 rounded-xl text-xs font-bold shadow-xs transition cursor-pointer"
            >
              <Download className="w-3.5 h-3.5" />
              <span>تثبيت التطبيق</span>
            </button>
          )}

          <button
            type="button"
            onClick={() => setShowPhoneModal(true)}
            className="inline-flex items-center gap-1.5 bg-white/15 hover:bg-white/25 border border-white/20 text-white px-3 py-1.5 rounded-xl text-xs font-bold transition cursor-pointer"
            title="فتح النظام وتثبيته على الهاتف عبر رمز QR"
          >
            <Smartphone className="w-4 h-4 text-teal-300" />
            <span className="hidden sm:inline">ربط الهاتف (QR)</span>
          </button>

          <div className="hidden xl:flex items-center gap-2 bg-emerald-500/15 border border-emerald-400/40 text-emerald-200 px-3 py-1 rounded-full text-xs font-semibold">
            <span className="w-2 h-2 rounded-full bg-emerald-400 animate-pulse" />
            <Wifi className="w-3.5 h-3.5" />
            <span>الخادم المحلي متصل (LAN Offline-Ready)</span>
          </div>

          {user && (
            <div className="flex items-center gap-2 bg-white/10 px-3 py-1.5 rounded-xl text-xs">
              <div className="text-right">
                <div className="font-bold leading-tight">{user.full_name}</div>
                <div className="text-teal-300 text-[11px]">{ROLE_AR[user.role] || user.role}</div>
              </div>
              <button
                type="button"
                onClick={logout}
                title="تسجيل الخروج"
                className="mr-1 p-1.5 rounded-lg hover:bg-rose-500/25 text-slate-200 hover:text-white transition cursor-pointer"
              >
                <LogOut className="w-4 h-4" />
              </button>
            </div>
          )}
        </div>
      </header>

      <div className="flex flex-1 min-h-0">
        {/* Right Sidebar (RTL) matching Fig 3.9 */}
        <aside className="w-64 bg-white border-l border-slate-200 shrink-0 hidden lg:flex flex-col justify-between p-3">
          <nav className="space-y-1">
            {visibleNav.map((item) => {
              const Icon = item.icon;
              const isActive = activePage === item.id;
              return (
                <button
                  key={item.id}
                  type="button"
                  onClick={() => onNavigate(item.id)}
                  className={`w-full flex items-center gap-3 px-3.5 py-2.5 rounded-xl text-sm font-semibold transition cursor-pointer ${
                    isActive
                      ? 'bg-[#1B365D] text-white shadow-xs'
                      : 'text-slate-700 hover:bg-slate-100 hover:text-[#1B365D]'
                  }`}
                >
                  <Icon className={`w-4 h-4 shrink-0 ${isActive ? 'text-teal-300' : 'text-slate-500'}`} />
                  <span className="truncate">{item.label}</span>
                </button>
              );
            })}
          </nav>

          <div className="mt-6 p-3.5 rounded-xl bg-slate-50 border border-slate-200 text-xs text-slate-600 space-y-1">
            <div className="font-bold text-[#1B365D]">مؤسسة: {tenantUsername}</div>
            <p className="leading-relaxed">
              قاعدة بيانات محلية معزولة (<span className="font-mono">tenant_{tenantUsername}.db</span>) جاهزة للمزامنة الخارجية.
            </p>
          </div>
        </aside>

        {/* Mobile bottom/top nav strip */}
        <div className="flex-1 flex flex-col min-w-0">
          <div className="lg:hidden flex items-center gap-2 overflow-x-auto bg-white border-b border-slate-200 px-3 py-2">
            {visibleNav.map((item) => (
              <button
                key={item.id}
                type="button"
                onClick={() => onNavigate(item.id)}
                className={`px-3 py-1.5 rounded-lg text-xs font-semibold whitespace-nowrap ${
                  activePage === item.id ? 'bg-[#1B365D] text-white' : 'bg-slate-100 text-slate-700'
                }`}
              >
                {item.label}
              </button>
            ))}
          </div>

          <main className="flex-1 p-4 lg:p-6 max-w-7xl w-full mx-auto">{children}</main>
        </div>
      </div>

      {/* Connect Mobile Phone via QR / PWA Modal */}
      <Modal
        open={showPhoneModal}
        title="فتح وتثبيت تطبيق SEAS على الهاتف المحمول"
        onClose={() => setShowPhoneModal(false)}
        maxWidthClass="max-w-md"
      >
        <div className="space-y-4 text-center">
          <p className="text-sm text-slate-600 leading-relaxed">
            امسح رمز QR التالي بكاميرا هاتفك (أندرويد أو آيفون) المتصل بنفس شبكة الواي فاي لفتح النظام والتصحيح الفوري بكاميرا الهاتف:
          </p>
          <div className="inline-block p-3 bg-white border-2 border-[#1B365D]/20 rounded-2xl shadow-xs">
            <img src="/api/lan-connect-qr" alt="SEAS LAN QR Code" className="w-52 h-52 mx-auto" />
          </div>
          <div className="bg-slate-100 rounded-xl px-3.5 py-2.5 font-mono text-sm font-bold text-[#1B365D]" dir="ltr">
            {lanUrl}
          </div>
          <div className="text-right bg-teal-50 border border-teal-200 rounded-xl p-3.5 text-xs text-teal-900 space-y-1.5">
            <div className="font-bold text-teal-950">خطوات الاستخدام والتثبيت السريع على الجوال:</div>
            <p>1. افتح الرابط أعلاه في متصفح Chrome (أندرويد) أو Safari (آيفون).</p>
            <p>2. اضغط القائمة واختر <strong>"إضافة إلى الشاشة الرئيسية / Install App"</strong> ليظهر كتطبيق SEAS مستقل.</p>
            <p>3. ادخل إلى <strong>"المسح والتصحيح الآلي (OMR)"</strong> واضغط <strong>"التقاط مباشر بكاميرا الهاتف"</strong> لتصحيح الأوراق فوراً.</p>
          </div>
        </div>
      </Modal>
    </div>
  );
};
