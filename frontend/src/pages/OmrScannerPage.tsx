import React, { useEffect, useRef, useState } from 'react';
import {
  Camera,
  Upload,
  Sparkles,
  CheckCircle2,
  AlertTriangle,
  XCircle,
  Zap,
  RefreshCw,
  Timer,
  ScanLine,
  SlidersHorizontal,
  BarChart3,
} from 'lucide-react';
import { apiFetch, getToken } from '../api/client';
import { Exam } from '../types';
import { WorkflowStepper } from '../components/WorkflowStepper';
import { NavPage } from '../components/Layout';

interface OmrAnswerDetail {
  version_question_id: string;
  question_number: number;
  question_type: string;
  stem_text: string;
  available_options: string[];
  detected_option: string;
  correct_option: string;
  is_correct: boolean;
  flag_status: 'OK' | 'BLANK' | 'DOUBLE_MARK' | 'MANUAL_OVERRIDE';
  marks: number;
  earned_marks: number;
  fill_ratios: Record<string, number>;
}

interface OmrScanResult {
  sheet_id: string;
  exam_id: string;
  exam_title: string;
  subject_name: string;
  student_id: string;
  student_code: string;
  student_name: string;
  version_code: string;
  version_label_ar: string;
  qr_payload: string;
  perspective_corrected: boolean;
  processing_ms: number;
  total_score: number;
  total_marks: number;
  percentage: number;
  correct_cnt: number;
  wrong_cnt: number;
  blank_cnt: number;
  double_mark_cnt: number;
  requires_review: boolean;
  saved: boolean;
  sync_status: string;
  grader_only_mode?: boolean;
  answers?: OmrAnswerDetail[];
  annotated_preview_base64?: string | null;
}

const OPT_AR: Record<string, string> = {
  '1': '1',
  '2': '2',
  '3': '3',
  '4': '4',
  A: '1',
  B: '2',
  C: '3',
  D: '4',
  T: 'ص',
  F: 'خ',
  BLANK: 'فارغ',
  MULTI: 'مزدوج',
};

interface OmrScannerPageProps {
  onNavigate: (page: NavPage) => void;
  onOpenReport: (examId: string) => void;
}

export const OmrScannerPage: React.FC<OmrScannerPageProps> = ({ onNavigate, onOpenReport }) => {
  const [mode, setMode] = useState<'upload' | 'camera' | 'demo'>('demo');
  const [exams, setExams] = useState<Exam[]>([]);
  const [demoExamId, setDemoExamId] = useState('');
  const [demoStudentIdx, setDemoStudentIdx] = useState(0);
  const [demoTilt, setDemoTilt] = useState(true);
  const [demoShadow, setDemoShadow] = useState(true);
  const [demoAnomalies, setDemoAnomalies] = useState(true);

  const [fillThreshold, setFillThreshold] = useState(0.45);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const [result, setResult] = useState<OmrScanResult | null>(null);
  const [rawDemoPreview, setRawDemoPreview] = useState<string | null>(null);
  const [overrideSelections, setOverrideSelections] = useState<Record<number, string>>({});
  const [savingOverride, setSavingOverride] = useState(false);
  const [showRatios, setShowRatios] = useState(false);

  // Batch scan history
  const [recentScans, setRecentScans] = useState<OmrScanResult[]>([]);

  // Live Camera refs
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const streamRef = useRef<MediaStream | null>(null);
  const [cameraActive, setCameraActive] = useState(false);
  const [torchOn, setTorchOn] = useState(false);

  useEffect(() => {
    apiFetch<Exam[]>('/api/exams')
      .then((list) => {
        setExams(list);
        if (list.length > 0) setDemoExamId(list[0].id);
      })
      .catch(() => {});

    return () => stopCamera();
  }, []);

  const stopCamera = () => {
    if (streamRef.current) {
      streamRef.current.getTracks().forEach((t) => t.stop());
      streamRef.current = null;
    }
    setCameraActive(false);
    setTorchOn(false);
  };

  const startCamera = async () => {
    setError('');
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: {
          facingMode: { ideal: 'environment' },
          width: { ideal: 1920 },
          height: { ideal: 1080 },
        },
        audio: false,
      });
      streamRef.current = stream;
      if (videoRef.current) {
        videoRef.current.srcObject = stream;
        await videoRef.current.play();
      }
      setCameraActive(true);
    } catch {
      setError('تعذر فتح الكاميرا (تأكد من منح صلاحية الكاميرا للمتصفح أو استخدم وضع رفع الصور / الاختبار الفوري).');
    }
  };

  const toggleTorch = async () => {
    if (!streamRef.current) return;
    const track = streamRef.current.getVideoTracks()[0];
    if (!track) return;
    try {
      const next = !torchOn;
      await track.applyConstraints({ advanced: [{ torch: next } as MediaTrackConstraintSet] });
      setTorchOn(next);
    } catch {
      setError('ميزة الفلاش غير مدعومة على كاميرا هذا الجهاز.');
    }
  };

  const scanImageBlob = async (blob: Blob, filename: string) => {
    setScanning(true);
    setError('');
    setNotice('');
    try {
      const fd = new FormData();
      fd.append('file', blob, filename);
      fd.append('fill_threshold', String(fillThreshold));
      fd.append('save_result', 'true');
      fd.append('device_id', mode === 'camera' ? 'web-live-camera' : 'web-omr-scanner');

      const scanRes = await apiFetch<OmrScanResult>('/api/omr/scan', {
        method: 'POST',
        body: fd,
      });
      setResult(scanRes);
      setOverrideSelections({});
      setRecentScans((prev) => [scanRes, ...prev.filter((p) => p.sheet_id !== scanRes.sheet_id)].slice(0, 8));
      setNotice(
        `تم التصحيح بنجاح خلال ${scanRes.processing_ms} مللي ثانية (${(scanRes.processing_ms / 1000).toFixed(2)} ثانية) وحُفظت الدرجة تلقائياً.`
      );
    } catch (err) {
      setError(err instanceof Error ? err.message : 'فشل المسح البصري للورقة');
    } finally {
      setScanning(false);
    }
  };

  const captureFromCamera = () => {
    if (!videoRef.current || !canvasRef.current) return;
    const video = videoRef.current;
    const canvas = canvasRef.current;
    canvas.width = video.videoWidth || 1280;
    canvas.height = video.videoHeight || 960;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
    canvas.toBlob(
      (blob) => {
        if (blob) scanImageBlob(blob, 'camera_capture.jpg');
      },
      'image/jpeg',
      0.92
    );
  };

  const handleFileUpload = async (files: FileList | null) => {
    if (!files || files.length === 0) return;
    setRawDemoPreview(null);
    for (const file of Array.from(files)) {
      await scanImageBlob(file, file.name);
    }
  };

  const handleRunLiveDemoScan = async () => {
    if (!demoExamId) return;
    setScanning(true);
    setError('');
    setNotice('');
    try {
      const token = getToken();
      const url = `/api/omr/demo-sheet/${demoExamId}?student_index=${demoStudentIdx}&tilt=${demoTilt}&shadow=${demoShadow}&anomalies=${demoAnomalies}`;
      const res = await fetch(url, {
        headers: token ? { Authorization: `Bearer ${token}` } : {},
      });
      if (!res.ok) throw new Error('تعذر توليد ورقة الاختبار التجريبية');
      const blob = await res.blob();
      if (rawDemoPreview) URL.revokeObjectURL(rawDemoPreview);
      setRawDemoPreview(URL.createObjectURL(blob));
      await scanImageBlob(blob, `demo_student_${demoStudentIdx}.jpg`);
      setDemoStudentIdx((prev) => prev + 1);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر تنفيذ الاختبار');
      setScanning(false);
    }
  };

  const handleApplyOverrides = async () => {
    if (!result) return;
    const overrides = Object.entries(overrideSelections).map(([qno, opt]) => ({
      question_number: Number(qno),
      selected_option: opt,
    }));
    if (overrides.length === 0) return;

    setSavingOverride(true);
    setError('');
    try {
      const updated = await apiFetch<{
        total_score: number;
        total_marks: number;
        percentage: number;
        correct_cnt: number;
        wrong_cnt: number;
        blank_cnt: number;
        double_mark_cnt: number;
        requires_review: boolean;
        message: string;
      }>(`/api/omr/sheets/${result.sheet_id}/override`, {
        method: 'PATCH',
        body: JSON.stringify({ overrides, mark_reviewed: true }),
      });

      setResult((prev) => {
        if (!prev) return null;
        return {
          ...prev,
          total_score: updated.total_score,
          percentage: updated.percentage,
          correct_cnt: updated.correct_cnt,
          wrong_cnt: updated.wrong_cnt,
          blank_cnt: updated.blank_cnt,
          double_mark_cnt: updated.double_mark_cnt,
          requires_review: updated.requires_review,
          answers: (prev.answers || []).map((a) => {
            const ov = overrideSelections[a.question_number];
            if (!ov) return a;
            const isCorr = ov === a.correct_option;
            return {
              ...a,
              detected_option: ov,
              flag_status: 'MANUAL_OVERRIDE',
              is_correct: isCorr,
              earned_marks: isCorr ? a.marks : 0,
            };
          }),
        };
      });
      setOverrideSelections({});
      setNotice(updated.message);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'تعذر اعتماد التعديل');
    } finally {
      setSavingOverride(false);
    }
  };

  const flaggedAnswers = (result?.answers || []).filter((a) => a.flag_status === 'DOUBLE_MARK' || a.flag_status === 'BLANK');

  return (
    <div className="space-y-5">
      <WorkflowStepper
        activeStep={3}
        onSelectStep={(step) => {
          if (step === 1) onNavigate('create-exam');
          if (step === 2) onNavigate('exams');
        }}
      />

      <div className="flex flex-col md:flex-row md:items-center justify-between gap-3">
        <div>
          <h2 className="text-2xl font-extrabold text-[#1B365D]">محرك المسح والتصحيح البصري الآلي (OpenCV OMR)</h2>
          <p className="text-sm text-slate-500 mt-0.5">
            تصحيح فوري (أقل من ثانيتين) مع تصحيح الميلان، العتبة التكيفية للظلال، قراءة QR، وتنبيهات التظليل المزدوج والفارغ.
          </p>
        </div>

        {/* Mode Tabs */}
        <div className="flex items-center gap-1.5 bg-white border border-slate-200 p-1 rounded-xl">
          <button
            type="button"
            onClick={() => {
              stopCamera();
              setMode('demo');
            }}
            className={`inline-flex items-center gap-1.5 px-3 py-2 rounded-lg text-xs font-bold transition cursor-pointer ${
              mode === 'demo' ? 'bg-teal-600 text-white' : 'text-slate-600 hover:bg-slate-100'
            }`}
          >
            <Sparkles className="w-4 h-4" />
            <span>اختبار فوري للمحرك</span>
          </button>
          <button
            type="button"
            onClick={() => {
              stopCamera();
              setMode('upload');
            }}
            className={`inline-flex items-center gap-1.5 px-3 py-2 rounded-lg text-xs font-bold transition cursor-pointer ${
              mode === 'upload' ? 'bg-[#1B365D] text-white' : 'text-slate-600 hover:bg-slate-100'
            }`}
          >
            <Upload className="w-4 h-4" />
            <span>رفع صور الأوراق</span>
          </button>
          <button
            type="button"
            onClick={() => setMode('camera')}
            className={`inline-flex items-center gap-1.5 px-3 py-2 rounded-lg text-xs font-bold transition cursor-pointer ${
              mode === 'camera' ? 'bg-[#1B365D] text-white' : 'text-slate-600 hover:bg-slate-100'
            }`}
          >
            <Camera className="w-4 h-4" />
            <span>الكاميرا الحية</span>
          </button>
        </div>
      </div>

      {notice && (
        <div className="p-3.5 rounded-xl bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm font-bold flex items-center gap-2">
          <CheckCircle2 className="w-5 h-5 shrink-0" />
          <span>{notice}</span>
        </div>
      )}
      {error && (
        <div className="p-3.5 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 text-sm font-semibold">
          {error}
        </div>
      )}

      {/* Capture / Input Card */}
      <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
        {/* Sensitivity calibration slider */}
        <div className="flex flex-wrap items-center justify-between gap-3 pb-3 border-b border-slate-100">
          <div className="flex items-center gap-2 text-xs font-bold text-slate-600">
            <SlidersHorizontal className="w-4 h-4 text-teal-600" />
            <span>عتبة كثافة التظليل المعايرة (Bubble Fill-Ratio Threshold):</span>
            <span className="px-2 py-0.5 rounded bg-teal-50 text-teal-800 font-mono">
              {Math.round(fillThreshold * 100)}%
            </span>
          </div>
          <input
            type="range"
            min="0.30"
            max="0.65"
            step="0.05"
            value={fillThreshold}
            onChange={(e) => setFillThreshold(parseFloat(e.target.value))}
            className="w-44 accent-teal-600"
          />
        </div>

        {/* Mode 1: Instant Live OpenCV Test Sheet */}
        {mode === 'demo' && (
          <div className="space-y-4">
            <div className="p-4 rounded-xl bg-teal-50/70 border border-teal-200 text-sm text-teal-900">
              <strong>اختبار حي لمحرك OpenCV الحقيقي:</strong> يولّد النظام صورة ورقة إجابة حقيقية (بزواياها الأربع ورمز QR الموقّع وتظليل قلم واقعي + ميلان منظور + ظل يد اختياري) ثم يُدخلها فعلياً عبر خط معالجة الصور OpenCV لتشهد الدقة والسرعة مباشرةً!
            </div>
            <div className="grid grid-cols-1 md:grid-cols-3 gap-4 items-end">
              <div>
                <label className="block text-xs font-bold text-slate-600 mb-1">اختر الاختبار</label>
                <select
                  value={demoExamId}
                  onChange={(e) => {
                    setDemoExamId(e.target.value);
                    setDemoStudentIdx(0);
                  }}
                  className="w-full px-3 py-2.5 rounded-xl border border-slate-300 text-sm bg-white"
                >
                  {exams.map((ex) => (
                    <option key={ex.id} value={ex.id}>
                      {ex.title} ({ex.student_count} ورقة)
                    </option>
                  ))}
                </select>
              </div>

              <div className="flex flex-wrap gap-3 text-xs font-semibold text-slate-700 pb-2">
                <label className="inline-flex items-center gap-1.5 cursor-pointer">
                  <input type="checkbox" checked={demoTilt} onChange={(e) => setDemoTilt(e.target.checked)} className="accent-[#1B365D]" />
                  <span>ميلان الورقة (Perspective)</span>
                </label>
                <label className="inline-flex items-center gap-1.5 cursor-pointer">
                  <input type="checkbox" checked={demoShadow} onChange={(e) => setDemoShadow(e.target.checked)} className="accent-[#1B365D]" />
                  <span>ظل يد وإضاءة غير متجانسة</span>
                </label>
                <label className="inline-flex items-center gap-1.5 cursor-pointer">
                  <input type="checkbox" checked={demoAnomalies} onChange={(e) => setDemoAnomalies(e.target.checked)} className="accent-[#1B365D]" />
                  <span>حقن تظليل مزدوج + فارغ</span>
                </label>
              </div>

              <button
                type="button"
                onClick={handleRunLiveDemoScan}
                disabled={scanning || !demoExamId}
                className="inline-flex items-center justify-center gap-2 bg-[#1B365D] hover:bg-[#142a4a] disabled:opacity-50 text-white font-bold px-5 py-2.5 rounded-xl shadow-xs transition cursor-pointer"
              >
                <ScanLine className="w-5 h-5" />
                <span>{scanning ? 'جاري معالجة OpenCV...' : `مسح وتصحيح ورقة الطالب #${demoStudentIdx + 1}`}</span>
              </button>
            </div>
          </div>
        )}

        {/* Mode 2: File Upload / Batch Drop + Native Mobile Rear Camera */}
        {mode === 'upload' && (
          <div className="border-2 border-dashed border-slate-300 hover:border-teal-500 rounded-2xl p-6 sm:p-8 text-center bg-slate-50 transition space-y-4">
            <Upload className="w-10 h-10 text-teal-600 mx-auto" />
            <div className="font-bold text-slate-800">صوّر ورقة الإجابة مباشرةً بكاميرا الهاتف أو ارفع صور الأوراق</div>
            <p className="text-xs text-slate-500">
              يدعم التصوير المباشر بكاميرا الجوال الخلفية (حتى على الشبكة المحلية بدون HTTPS) أو رفع عدة صور دفعة واحدة.
            </p>
            <div className="flex flex-wrap items-center justify-center gap-3">
              <label className="inline-flex items-center gap-2 px-5 py-3 rounded-xl bg-[#1B365D] hover:bg-[#142a4a] text-white text-sm font-extrabold shadow-xs cursor-pointer">
                <Camera className="w-4 h-4 text-teal-300" />
                <span>{scanning ? 'جاري المعالجة...' : 'التقاط مباشر بكاميرا الهاتف'}</span>
                <input
                  type="file"
                  accept="image/*"
                  capture="environment"
                  disabled={scanning}
                  onChange={(e) => handleFileUpload(e.target.files)}
                  className="hidden"
                />
              </label>
              <label className="inline-flex items-center gap-2 px-5 py-3 rounded-xl bg-teal-600 hover:bg-teal-700 text-white text-sm font-bold cursor-pointer">
                <Upload className="w-4 h-4" />
                <span>{scanning ? 'جاري المعالجة...' : 'اختيار صور من الجهاز (فردي / دفعة)'}</span>
                <input
                  type="file"
                  accept="image/*"
                  multiple
                  disabled={scanning}
                  onChange={(e) => handleFileUpload(e.target.files)}
                  className="hidden"
                />
              </label>
            </div>
          </div>
        )}

        {/* Mode 3: Live Camera with 4-Corner Alignment Overlay (FR-10, Fig 3.10) */}
        {mode === 'camera' && (
          <div className="space-y-3">
            <div className="relative bg-slate-900 rounded-2xl overflow-hidden aspect-[4/3] max-h-[480px] mx-auto flex items-center justify-center">
              <video ref={videoRef} playsInline muted className="w-full h-full object-cover" />
              <canvas ref={canvasRef} className="hidden" />

              {/* 4-Corner Alignment Overlay matching Fig 3.10 */}
              {cameraActive && (
                <div className="absolute inset-6 pointer-events-none border-2 border-emerald-400/60 rounded-xl">
                  <div className="absolute -top-1 -right-1 w-8 h-8 border-t-4 border-r-4 border-emerald-400 rounded-tr-lg" />
                  <div className="absolute -top-1 -left-1 w-8 h-8 border-t-4 border-l-4 border-emerald-400 rounded-tl-lg" />
                  <div className="absolute -bottom-1 -right-1 w-8 h-8 border-b-4 border-r-4 border-emerald-400 rounded-br-lg" />
                  <div className="absolute -bottom-1 -left-1 w-8 h-8 border-b-4 border-l-4 border-emerald-400 rounded-bl-lg" />
                  <div className="absolute top-3 inset-x-0 text-center">
                    <span className="bg-black/60 text-emerald-300 text-xs font-bold px-3 py-1 rounded-full">
                      طابق علامات الزوايا الأربع للورقة داخل الإطار الأخضر
                    </span>
                  </div>
                </div>
              )}

              {!cameraActive && (
                <div className="text-center text-white space-y-3 p-6">
                  <Camera className="w-12 h-12 text-teal-400 mx-auto" />
                  <p className="text-sm text-slate-300">اضغط لتشغيل الكاميرا الحية أو استخدم الكاميرا الأصلية للهاتف مباشرةً</p>
                  <div className="flex flex-wrap items-center justify-center gap-3">
                    <button
                      type="button"
                      onClick={startCamera}
                      className="px-5 py-2.5 rounded-xl bg-teal-500 hover:bg-teal-600 text-white font-bold text-sm cursor-pointer"
                    >
                      تشغيل البث الحي بالكاميرا
                    </button>
                    <label className="inline-flex items-center gap-1.5 px-5 py-2.5 rounded-xl bg-white/15 hover:bg-white/25 border border-white/25 text-white font-bold text-sm cursor-pointer">
                      <Camera className="w-4 h-4" />
                      <span>كاميرا الجوال المباشرة (LAN)</span>
                      <input
                        type="file"
                        accept="image/*"
                        capture="environment"
                        disabled={scanning}
                        onChange={(e) => handleFileUpload(e.target.files)}
                        className="hidden"
                      />
                    </label>
                  </div>
                </div>
              )}
            </div>

            {cameraActive && (
              <div className="flex flex-wrap items-center justify-center gap-3">
                <button
                  type="button"
                  onClick={captureFromCamera}
                  disabled={scanning}
                  className="inline-flex items-center gap-2 px-6 py-3 rounded-xl bg-emerald-600 hover:bg-emerald-700 text-white font-extrabold text-sm shadow-sm cursor-pointer"
                >
                  <ScanLine className="w-5 h-5" />
                  <span>{scanning ? 'جاري المسح...' : 'التقاط وتصحيح الورقة فوراً'}</span>
                </button>
                <button
                  type="button"
                  onClick={toggleTorch}
                  className={`inline-flex items-center gap-1.5 px-4 py-3 rounded-xl border text-sm font-bold cursor-pointer ${
                    torchOn ? 'bg-amber-400 border-amber-500 text-slate-900' : 'bg-white border-slate-300 text-slate-700'
                  }`}
                >
                  <Zap className="w-4 h-4" />
                  <span>{torchOn ? 'إطفاء الفلاش' : 'تشغيل الفلاش'}</span>
                </button>
                <button
                  type="button"
                  onClick={stopCamera}
                  className="px-4 py-3 rounded-xl border border-slate-300 text-slate-600 text-sm font-bold cursor-pointer"
                >
                  إيقاف الكاميرا
                </button>
              </div>
            )}
          </div>
        )}
      </div>

      {/* Instant Result & Visual Review Section (Fig 3.10) */}
      {result && (
        <div className="grid grid-cols-1 lg:grid-cols-12 gap-5">
          {/* Right Panel: Grade Summary + Orange Anomaly Alerts + Manual Override */}
          <div className="lg:col-span-7 space-y-4">
            {/* Student Grade Banner */}
            <div className="bg-white border border-slate-200 rounded-2xl p-5 shadow-xs space-y-4">
              <div className="flex items-start justify-between gap-3 flex-wrap">
                <div>
                  <div className="flex items-center gap-2 text-xs font-bold text-teal-700 mb-1">
                    <span>تم التعرف التلقائي عبر QR</span>
                    <span>•</span>
                    <span>نموذج ({result.version_label_ar})</span>
                    {result.perspective_corrected && (
                      <span className="px-2 py-0.5 rounded-full bg-emerald-50 text-emerald-700 border border-emerald-200">
                        تم تصحيح المنظور والزوايا الأربع ✓
                      </span>
                    )}
                  </div>
                  <h3 className="text-xl font-extrabold text-[#1B365D]">{result.student_name}</h3>
                  <p className="text-xs text-slate-500 mt-0.5">
                    الرقم: <strong className="font-mono">{result.student_code}</strong> • {result.exam_title} ({result.subject_name})
                  </p>
                </div>

                {!result.grader_only_mode ? (
                  <div className="text-center bg-[#1B365D] text-white px-5 py-3 rounded-2xl min-w-28">
                    <div className="text-2xl font-extrabold">
                      {result.total_score} / {result.total_marks}
                    </div>
                    <div className="text-xs text-teal-300 font-bold">{result.percentage}%</div>
                  </div>
                ) : (
                  <div className="text-center bg-teal-600 text-white px-4 py-2.5 rounded-2xl text-xs font-extrabold">
                    تم الرفع والحفظ ✓
                    <div className="text-[11px] text-teal-100 font-normal mt-0.5">وضع المصحح (تصوير ورفع فقط)</div>
                  </div>
                )}
              </div>

              {/* Telemetry & Breakdown Badges */}
              <div className="grid grid-cols-2 sm:grid-cols-5 gap-2 text-center text-xs">
                <div className="p-2.5 rounded-xl bg-emerald-50 border border-emerald-200">
                  <div className="font-extrabold text-lg text-emerald-700">{result.correct_cnt}</div>
                  <div className="text-emerald-800 font-semibold">صحيحة</div>
                </div>
                <div className="p-2.5 rounded-xl bg-rose-50 border border-rose-200">
                  <div className="font-extrabold text-lg text-rose-700">{result.wrong_cnt}</div>
                  <div className="text-rose-800 font-semibold">خاطئة</div>
                </div>
                <div className="p-2.5 rounded-xl bg-amber-50 border border-amber-300">
                  <div className="font-extrabold text-lg text-amber-700">{result.double_mark_cnt}</div>
                  <div className="text-amber-900 font-semibold">تظليل مزدوج</div>
                </div>
                <div className="p-2.5 rounded-xl bg-orange-50 border border-orange-300">
                  <div className="font-extrabold text-lg text-orange-700">{result.blank_cnt}</div>
                  <div className="text-orange-900 font-semibold">أسئلة فارغة</div>
                </div>
                <div className="p-2.5 rounded-xl bg-slate-100 border border-slate-200">
                  <div className="font-extrabold text-lg text-[#1B365D] flex items-center justify-center gap-1">
                    <Timer className="w-4 h-4 text-teal-600" />
                    <span>{(result.processing_ms / 1000).toFixed(2)}s</span>
                  </div>
                  <div className="text-slate-600 font-semibold">زمن المعالجة</div>
                </div>
              </div>

              {!result.grader_only_mode && (
                <div className="flex items-center justify-between pt-1">
                  <button
                    type="button"
                    onClick={() => setShowRatios((v) => !v)}
                    className="text-xs font-bold text-[#1B365D] hover:underline cursor-pointer"
                  >
                    {showRatios ? 'إخفاء جدول كثافة التظليل (Fill Ratios)' : 'عرض تفاصيل كثافة التظليل لكل سؤال (OpenCV)'}
                  </button>
                  <button
                    type="button"
                    onClick={() => onOpenReport(result.exam_id)}
                    className="inline-flex items-center gap-1.5 text-xs font-bold text-teal-700 hover:underline cursor-pointer"
                  >
                    <BarChart3 className="w-4 h-4" />
                    <span>فتح كشف الدرجات وتحليل الصعوبة</span>
                  </button>
                </div>
              )}
            </div>

            {/* Orange Alert Panel for Double Mark / Blank Manual Override (FR-14) */}
            {flaggedAnswers.length > 0 && (
              <div className="bg-amber-50 border-2 border-amber-400 rounded-2xl p-5 space-y-4 shadow-xs">
                <div className="flex items-center gap-2 text-amber-900 font-extrabold">
                  <AlertTriangle className="w-5 h-5 text-amber-600 shrink-0" />
                  <span>تنبيه مراجعة فورية ({flaggedAnswers.length} حالة تحتاج تأكيد المعلم بلمسة واحدة)</span>
                </div>

                <div className="space-y-3">
                  {flaggedAnswers.map((ans) => {
                    const chosen = overrideSelections[ans.question_number] || '';
                    return (
                      <div key={ans.question_number} className="bg-white border border-amber-200 rounded-xl p-3.5 space-y-2.5">
                        <div className="flex items-center justify-between gap-2 flex-wrap">
                          <div className="font-bold text-sm text-slate-900">
                            سؤال {ans.question_number}:{' '}
                            <span className="text-amber-700">
                              {ans.flag_status === 'DOUBLE_MARK' ? 'تظليل مزدوج (إجابتان)' : 'سؤال متروك فارغاً'}
                            </span>
                          </div>
                          <span className="text-xs text-slate-500">
                            الإجابة الصحيحة للنموذج: <strong className="text-emerald-700">{OPT_AR[ans.correct_option]}</strong>
                          </span>
                        </div>
                        <p className="text-xs text-slate-600">{ans.stem_text}</p>
                        <div className="flex flex-wrap items-center gap-2">
                          <span className="text-xs font-bold text-slate-600">اعتماد الإجابة:</span>
                          {ans.available_options.map((opt) => (
                            <button
                              key={opt}
                              type="button"
                              onClick={() =>
                                setOverrideSelections((prev) => ({ ...prev, [ans.question_number]: opt }))
                              }
                              className={`px-3.5 py-1.5 rounded-lg text-xs font-extrabold border transition cursor-pointer ${
                                chosen === opt
                                  ? 'bg-[#1B365D] text-white border-[#1B365D]'
                                  : 'bg-slate-50 hover:bg-slate-100 text-slate-800 border-slate-300'
                              }`}
                            >
                              {OPT_AR[opt] || opt}
                            </button>
                          ))}
                          <button
                            type="button"
                            onClick={() =>
                              setOverrideSelections((prev) => ({ ...prev, [ans.question_number]: 'BLANK' }))
                            }
                            className={`px-3 py-1.5 rounded-lg text-xs font-bold border transition cursor-pointer ${
                              chosen === 'BLANK'
                                ? 'bg-slate-700 text-white border-slate-700'
                                : 'bg-white text-slate-600 border-slate-300'
                            }`}
                          >
                            إبقاء فارغ (0)
                          </button>
                        </div>
                      </div>
                    );
                  })}
                </div>

                <div className="flex justify-end">
                  <button
                    type="button"
                    disabled={savingOverride || Object.keys(overrideSelections).length === 0}
                    onClick={handleApplyOverrides}
                    className="inline-flex items-center gap-2 px-5 py-2.5 rounded-xl bg-amber-600 hover:bg-amber-700 disabled:opacity-50 text-white font-bold text-sm cursor-pointer"
                  >
                    <RefreshCw className="w-4 h-4" />
                    <span>{savingOverride ? 'جاري التحديث...' : 'اعتماد قرار المعلم وتحديث الدرجة'}</span>
                  </button>
                </div>
              </div>
            )}

            {/* Detailed Question-by-Question Fill Ratios Table */}
            {showRatios && (
              <div className="bg-white border border-slate-200 rounded-2xl overflow-hidden shadow-xs">
                <table className="w-full text-xs text-right">
                  <thead className="bg-slate-100 text-slate-700">
                    <tr>
                      <th className="px-3 py-2">س</th>
                      <th className="px-3 py-2">المكتشف</th>
                      <th className="px-3 py-2">الصحيح</th>
                      <th className="px-3 py-2">كثافة التظليل (Fill Ratio)</th>
                      <th className="px-3 py-2 text-center">النتيجة</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100">
                    {(result.answers || []).map((a) => (
                      <tr key={a.question_number} className="hover:bg-slate-50">
                        <td className="px-3 py-2 font-bold">{a.question_number}</td>
                        <td className="px-3 py-2 font-bold">{OPT_AR[a.detected_option] || a.detected_option}</td>
                        <td className="px-3 py-2 font-bold text-emerald-700">{OPT_AR[a.correct_option] || a.correct_option}</td>
                        <td className="px-3 py-2 font-mono text-[11px] text-slate-600">
                          {Object.entries(a.fill_ratios)
                            .map(([k, v]) => `${OPT_AR[k] || k}:${Math.round(v * 100)}%`)
                            .join(' | ')}
                        </td>
                        <td className="px-3 py-2 text-center">
                          {a.is_correct ? (
                            <CheckCircle2 className="w-4 h-4 text-emerald-600 mx-auto" />
                          ) : a.flag_status === 'DOUBLE_MARK' || a.flag_status === 'BLANK' ? (
                            <AlertTriangle className="w-4 h-4 text-amber-500 mx-auto" />
                          ) : (
                            <XCircle className="w-4 h-4 text-rose-500 mx-auto" />
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          {/* Left Panel: Annotated Warped Sheet Visual Proof */}
          <div className="lg:col-span-5 space-y-4">
            <div className="bg-white border border-slate-200 rounded-2xl p-4 shadow-xs space-y-3">
              <div className="flex items-center justify-between">
                <h4 className="font-bold text-sm text-[#1B365D]">المعاينة البصرية بعد تصحيح المنظور (OpenCV)</h4>
                <div className="flex items-center gap-2 text-[11px] font-bold">
                  <span className="text-emerald-700">● صحيح</span>
                  <span className="text-rose-600">● خطأ</span>
                  <span className="text-amber-600">● تنبيه</span>
                </div>
              </div>

              {result.annotated_preview_base64 && (
                <img
                  src={result.annotated_preview_base64}
                  alt="SEAS Annotated OMR Sheet"
                  className="w-full rounded-xl border border-slate-200 shadow-xs"
                />
              )}

              {rawDemoPreview && (
                <details className="text-xs text-slate-600">
                  <summary className="cursor-pointer font-bold text-teal-700">
                    قارن مع الصورة الأصلية المائلة والمظللة قبل التصحيح
                  </summary>
                  <img
                    src={rawDemoPreview}
                    alt="Original Tilted Sheet Before OpenCV Dewarp"
                    className="w-full rounded-xl border border-slate-200 mt-2"
                  />
                </details>
              )}
            </div>
          </div>
        </div>
      )}

      {/* Recent Scanned Queue */}
      {recentScans.length > 0 && (
        <div className="bg-white border border-slate-200 rounded-2xl p-4 shadow-xs">
          <h4 className="font-bold text-sm text-[#1B365D] mb-3">الأوراق المصحّحة في هذه الجلسة ({recentScans.length})</h4>
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-2.5">
            {recentScans.map((s) => (
              <button
                key={s.sheet_id}
                type="button"
                onClick={() => setResult(s)}
                className={`p-3 rounded-xl border text-right transition cursor-pointer ${
                  result?.sheet_id === s.sheet_id
                    ? 'border-[#1B365D] bg-blue-50/50'
                    : 'border-slate-200 hover:bg-slate-50'
                }`}
              >
                <div className="font-bold text-sm text-slate-900 truncate">{s.student_name}</div>
                <div className="flex items-center justify-between text-xs mt-1">
                  <span className="text-slate-500">نموذج ({s.version_label_ar})</span>
                  <span className="font-extrabold text-teal-700">
                    {s.total_score}/{s.total_marks} ({s.percentage}%)
                  </span>
                </div>
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
};
