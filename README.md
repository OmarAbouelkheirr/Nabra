# نبرة (Nabra) — Quran Reciter Recognition

تطبيق محلي للتعرّف على قارئ القرآن الكريم من مقطع صوتي (10 ثواني بالمايك أو ملف صوتي مرفوع) باستخدام خصائص `MFCC` وموديل `SVM (RBF)` مع رفض القارئ غير المعروف («القارئ غير معروف»).

## المتطلبات على Windows
- **Python 3.11+** (تم الاختبار على Python 3.13)
- **FFmpeg** و**FFprobe** متاحان في `PATH`
- التسجيلات المحلية في `D:\صوتيات\القرآن الكريم` (تُقرأ مباشرةً من فولدراتها بدون نقل)

## هيكل المشروع
- `config.json`: إعدادات المسارات، القرّاء، تقسيم السور، خصائص الصوت والـMFCC، ومنفذ التشغيل (`127.0.0.1:8767`).
- `manifest.csv`: فهرس الملفات الـ44 المستخدمة في التدريب والتقييم والاختبار.
- `segments_10s.csv` و`segments_5s.csv`: سجل المقاطع المستخرجة (اسم الملف وتوقيت البداية ومستوى الصوت).
- `src/manifest.py`: إنشاء وفحص `manifest.csv` وكشف أي ملفات مكررة.
- `src/audio.py`: التحويل عبر FFmpeg إلى `16 kHz mono`، استبعاد السكوت، واستخراج `40` ميزة MFCC (نفس الدالة في التدريب والتنبّؤ).
- `src/train_eval.py`: تدريب `SVM (RBF)` و`KNN`، التحقق المتقاطع بالسورة (`GroupKFold`)، ضبط حدّ الرفض على التقييم، والتقييم النهائي وتجربة 5 ثواني.
- `src/app.py` و`static/index.html`: خادم FastAPI وواجهة عربية بسيطة («اسمع بالمايك» و«اختار ملف صوتي»).
- `models/svm_model.joblib` و`models/knn_model.joblib`: الموديلان المدرّبان.
- `reports/evaluation_report.md` و`reports/metrics.json`: تقرير الاختبار الكامل.

## تعليمات التشغيل على Windows (PowerShell)

### 1. تشغيل الديمو مباشرةً (الطريقة الأسرع)
افتح PowerShell داخل مجلد `Quran Reader SVM Lab` وشغّل:
```powershell
.\scripts\run_demo.ps1
```
ثم افتح المتصفح على:
```
http://127.0.0.1:8767
```

### 2. التشغيل اليدوي خطوة بخطوة
```powershell
# (اختياري) إنشاء البيئة الافتراضية وتثبيت الحزم إذا لم تكن موجودة
python -m venv .venv
.\.venv\Scripts\pip install -r requirements.txt

# 1) إنشاء/تحديث الـmanifest
.\.venv\Scripts\python.exe -m src.manifest

# 2) إعادة تدريب الموديلين وتوليد التقارير
.\.venv\Scripts\python.exe -m src.train_eval

# 3) تشغيل اختبار المسار الكامل (ملفات مرفوعة + مايك محاكى)
.\.venv\Scripts\python.exe -m scripts.test_e2e

# 4) تشغيل الواجهة المحلية على المنفذ المستقل 8767
.\.venv\Scripts\python.exe -m src.app
```

> المنفذ `127.0.0.1:8767` مستقل حتى يعمل التطبيق بجانب أي ديمو محلي آخر بدون تعارض.
