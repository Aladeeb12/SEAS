import React from 'react';
import { CheckCircle2, FilePlus2, Printer, Camera } from 'lucide-react';

interface WorkflowStepperProps {
  activeStep: 1 | 2 | 3;
  onSelectStep?: (step: 1 | 2 | 3) => void;
}

export const WorkflowStepper: React.FC<WorkflowStepperProps> = ({ activeStep, onSelectStep }) => {
  const steps = [
    {
      num: 1 as const,
      title: '1. أنشئ الاختبار',
      subtitle: 'اختر المادة والأسئلة الموضوعية وعدد النماذج',
      icon: FilePlus2,
    },
    {
      num: 2 as const,
      title: '2. اطبع أوراق الأسئلة والإجابة (PDF + QR)',
      subtitle: 'نماذج عشوائية (أ، ب، ج) وأوراق تظليل موحدة',
      icon: Printer,
    },
    {
      num: 3 as const,
      title: '3. صوّر الإجابات وصحّح آلياً (OMR)',
      subtitle: 'مسح فوري بكاميرا الهاتف / الويب + تقارير وتحليل صعوبة',
      icon: Camera,
    },
  ];

  return (
    <div className="bg-white border border-slate-200 rounded-2xl p-3.5 shadow-xs mb-5">
      <div className="grid grid-cols-1 md:grid-cols-3 gap-3">
        {steps.map((s) => {
          const Icon = s.icon;
          const isActive = activeStep === s.num;
          const isDone = activeStep > s.num;
          return (
            <button
              key={s.num}
              type="button"
              onClick={() => onSelectStep?.(s.num)}
              className={`flex items-center gap-3 text-right px-4 py-3 rounded-xl border transition cursor-pointer ${
                isActive
                  ? 'bg-[#1B365D] text-white border-[#1B365D] shadow-sm'
                  : isDone
                  ? 'bg-teal-50 text-teal-900 border-teal-200 hover:bg-teal-100'
                  : 'bg-slate-50 text-slate-600 border-slate-200 hover:bg-slate-100'
              }`}
            >
              <div
                className={`w-9 h-9 rounded-lg flex items-center justify-center shrink-0 ${
                  isActive
                    ? 'bg-white/15 text-white'
                    : isDone
                    ? 'bg-teal-600 text-white'
                    : 'bg-white text-slate-500 border border-slate-200'
                }`}
              >
                {isDone ? <CheckCircle2 className="w-5 h-5" /> : <Icon className="w-5 h-5" />}
              </div>
              <div className="min-w-0">
                <div className="font-bold text-sm truncate">{s.title}</div>
                <div
                  className={`text-xs truncate ${
                    isActive ? 'text-slate-200' : isDone ? 'text-teal-700' : 'text-slate-500'
                  }`}
                >
                  {s.subtitle}
                </div>
              </div>
            </button>
          );
        })}
      </div>
    </div>
  );
};
