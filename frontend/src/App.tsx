import React, { useEffect, useState } from 'react';
import { AuthProvider, useAuth } from './context/AuthContext';
import { Layout, NavPage } from './components/Layout';
import { LoginPage } from './pages/LoginPage';
import { OnboardingPage } from './pages/OnboardingPage';
import { DashboardPage } from './pages/DashboardPage';
import { HierarchyPage } from './pages/HierarchyPage';
import { TeachersPage } from './pages/TeachersPage';
import { StudentsPage } from './pages/StudentsPage';
import { QuestionBankPage } from './pages/QuestionBankPage';
import { ExamWizardPage } from './pages/ExamWizardPage';
import { ExamsListPage } from './pages/ExamsListPage';
import { OmrScannerPage } from './pages/OmrScannerPage';
import { ReportsPage } from './pages/ReportsPage';
import { StudentPortalPage } from './pages/StudentPortalPage';
import { BackupPage } from './pages/BackupPage';
import { UsersPage } from './pages/UsersPage';

const AppShell: React.FC = () => {
  const { user, institution, loading, refreshAuth } = useAuth();
  const [page, setPage] = useState<NavPage>('dashboard');
  const [highlightExamId, setHighlightExamId] = useState<string | null>(null);
  const [reportExamId, setReportExamId] = useState<string | null>(null);

  useEffect(() => {
    if (!user) return;
    if (user.role === 'STUDENT_PARENT') {
      setPage('student-portal');
    } else if (user.role === 'GRADER') {
      setPage('omr-scanner');
    } else {
      setPage('dashboard');
    }
  }, [user?.id, user?.role]);

  if (loading) {
    return (
      <div className="min-h-screen flex items-center justify-center bg-slate-50 text-[#1B365D] font-bold">
        جاري تهيئة نظام SEAS...
      </div>
    );
  }

  if (!user) {
    return <LoginPage />;
  }

  // Mandatory Institution Profile Onboarding Gate (Req 1)
  if (institution && !institution.profile_completed) {
    return <OnboardingPage />;
  }

  return (
    <Layout activePage={page} onNavigate={setPage} institutionName={institution?.name}>
      {page === 'student-portal' && <StudentPortalPage />}
      {page === 'dashboard' && <DashboardPage onNavigate={setPage} />}
      {page === 'hierarchy' && <HierarchyPage onInstitutionUpdated={() => refreshAuth()} />}
      {page === 'teachers' && <TeachersPage />}
      {page === 'students' && <StudentsPage />}
      {page === 'questions' && <QuestionBankPage />}
      {page === 'create-exam' && (
        <ExamWizardPage
          onNavigate={setPage}
          onExamCreated={(exam) => {
            setHighlightExamId(exam.id);
            setPage('exams');
          }}
        />
      )}
      {page === 'exams' && (
        <ExamsListPage
          highlightExamId={highlightExamId}
          onNavigate={setPage}
          onOpenReport={(id) => {
            setReportExamId(id);
            setPage('reports');
          }}
        />
      )}
      {page === 'omr-scanner' && (
        <OmrScannerPage
          onNavigate={setPage}
          onOpenReport={(id) => {
            setReportExamId(id);
            setPage('reports');
          }}
        />
      )}
      {page === 'reports' && <ReportsPage initialExamId={reportExamId} onNavigate={setPage} />}
      {page === 'backups' && <BackupPage />}
      {page === 'users' && <UsersPage />}
    </Layout>
  );
};

export const App: React.FC = () => (
  <AuthProvider>
    <AppShell />
  </AuthProvider>
);

export default App;
