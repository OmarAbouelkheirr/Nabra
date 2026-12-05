# Nabra | نبرة

**Offline Quran reciter, Surah and Ayah recognition for Android.**

نبرة تطبيق أندرويد للتعرّف على قارئ القرآن الكريم والسورة والآيات من مقطع صوتي، دون الحاجة إلى الإنترنت أو خدمات الذكاء الاصطناعي السحابية.

<p align="center">
  <img src="android_app/assets/images/nabra_icon.png" alt="Nabra app icon" width="120" />
</p>

![Platform](https://img.shields.io/badge/Android-ARM64-3DDC84)
![Flutter](https://img.shields.io/badge/Flutter-Dart-02569B)
![Inference](https://img.shields.io/badge/Inference-On--Device-26734D)
![Reciters](https://img.shields.io/badge/Reciters-31-blue)
![Quran](https://img.shields.io/badge/Quran-114%20Surahs-26734D)

## Demo & Download

- **Watch Demo Video:** [Nabra Offline Demo (Google Drive)](https://drive.google.com/file/d/1Li4O_cZ82DCyJn3Tnwp_GUWMsZrE7Rtb/view?usp=sharing)
- **Download Android APK (ARM64):** [app-release.apk (Google Drive)](https://drive.google.com/file/d/1T7oTxwTxZEjLTN5hump6Soc8nfNIRNml/view?usp=sharing)

## Overview

Nabra started as an applied Machine Learning project addressing a simple question: **who is reciting the Quran, and which passage is being recited?**

It combines pretrained speaker embeddings, classical machine learning, Quran-specific speech recognition, and sequence alignment in a single Arabic-first mobile application. Recognition runs on the device using bundled models and Quran text, without a backend or API key.

## Features

- **Reciter recognition:** identifies supported reciters from a 10-second microphone recording or imported media; 31 reciters are currently enrolled.
- **Surah and Ayah recognition:** identifies Quran passages, including partial Ayahs and consecutive Ayah ranges.
- **Authentic Quran text:** displays the corresponding canonical Uthmani text from the local dataset, rather than presenting raw ASR output as Quran text.
- **Unknown and ambiguous results:** rejects low-confidence reciter predictions and handles passages that cannot be uniquely identified.
- **Audio and video import:** extracts audio locally from supported media formats.
- **Share to Nabra:** accepts supported media files through the Android Share Sheet, including a selection flow for multiple files. Arbitrary web/video URLs are not supported.
- **Recognition history:** stores previous results and Quran references locally, without rerunning inference when viewing them.
- **Arabic UI:** RTL layouts, Cairo interface typography, Amiri Quran typography, and light/dark theme support.

## Architecture

```mermaid
flowchart TD
    A[Microphone / Audio / Video / Shared media] --> B[Native Android audio decoding]
    B --> C[Shared 16 kHz mono PCM]
    C --> D[Reciter recognition]
    D --> E[CAM++ and ResNet34 embeddings]
    E --> F[Weighted fusion and OvR RBF SVM]
    F --> G[Reciter prediction and rejection]
    C --> H[Quran passage recognition]
    H --> I[INT8 Conformer CTC ASR]
    I --> J[Normalization and inverted index]
    J --> K[Smith-Waterman local alignment]
    K --> L[Surah and Ayah references]
    G --> M[Unified recognition result]
    L --> M
    M --> N[Result UI and local history]
```

The two recognition engines run independently and sequentially on mobile to limit CPU contention and peak memory usage. Background Dart isolates keep inference off the UI thread. Failure in one engine does not discard a valid result from the other.

### Speaker recognition

- Pretrained **3D-Speaker CAM++** and **WeSpeaker ResNet34** ONNX encoders.
- L2-normalized weighted embedding fusion: CAM++ 75%, ResNet34 25%; combined dimension: 768.
- One-vs-Rest RBF SVM trained with scikit-learn (C = 5, gamma = 1.5 in the recorded evaluation).
- Decision-score rejection threshold: approximately -0.13004 in the current model metadata.
- Recording deduplication, mislabeled-file filtering, and microphone/reverberation augmentation.
- Surah-based or file-based splits depending on available recordings; a single-file split is used for Mustafa Ismail and has weaker recording-level independence.
- Compact QSVM v3 mobile export with deduplicated float16 support vectors and native Dart scoring.

The current approach uses pretrained speaker embeddings, rather than training a deep speaker encoder from scratch. MFCC and KNN remain part of the earlier research pipeline, not the current mobile recognition architecture.

### Quran passage recognition

| Component | Implementation |
|---|---|
| ASR | [Abdou/quran-asr-small](https://huggingface.co/Abdou/quran-asr-small), Conformer-CTC, INT8 |
| ASR model size | 34.41 MiB (36,081,772 bytes) |
| Runtime | Sherpa ONNX, CPU |
| Search | Deterministic Quran normalization, inverted word/bigram/trigram index |
| Alignment | Smith-Waterman local sequence alignment |
| Corpus | 114 Surahs, 6,236 numbered Ayahs; Hafs an Asim, Kufi numbering |
| Corpus asset | 1.41 MiB (1,474,403 bytes) |

The matcher tolerates transcription errors, incomplete Ayahs, repeated phrases and Basmala prefixes. Ambiguous passages are not forced into a single location. Non-Quran rejection is supported, but remains subject to evaluation.

## Evaluation

### Reciter recognition — 31 enrolled reciters

Recorded results from [metrics.json](reports/metrics.json), on 698 known-reciter test segments:

| Metric | Result |
|---|---:|
| Closed-set classification accuracy | 89.83% |
| Closed-set Macro-F1 | 87.88% |
| Correct identification after rejection | 86.39% (603/698) |
| Correct identification with simulated phone microphone and rejection | 81.66% (570/698) |
| Known-reciter validation segments | 1,718 |
| Training segments | 12,124 |

The latest [web E2E report](reports/e2e_results.json) records 29/31 successful upload cases, 4/4 simulated microphone cases, and successful silence rejection.

**Limitations:** the current 31-reciter test split contains no independent unknown-reciter samples. Impostor-based threshold tuning is not a substitute for an external open-set benchmark. Real hardware microphone testing is not recorded in that E2E report. The aggregate segment count in the metrics differs from the sum of its split counts; split counts are reported here without treating the aggregate as verified. The older [28-reciter evaluation report](reports/evaluation_report.md) is historical.

### Quran recognition — Tiny vs Small

Recorded experimental results from the [Quran recognition benchmark](experiments/quran_recognition/README.md) and [JSON report](experiments/quran_recognition/reports/model_comparison.json).

| Metric | Tiny INT8 | Small INT8 (selected) |
|---|---:|---:|
| Model size | 17.98 MiB | 34.41 MiB |
| Single-Ayah Surah accuracy (16 clips) | 93.8% | 93.8% |
| Mean WER | 4.39% | 2.11% |
| Mean CER | 1.88% | 1.44% |
| Multi-Ayah Surah accuracy (6 clips) | 100% | 100% |
| Repeated-Ayah ambiguity detection | 2/2 | 2/2 |
| Local Nabra Surah 88 clips | 14/14 | 14/14 |
| Non-Quran false acceptance (8 clips) | 1/8 | 0/8 |
| Median desktop CPU ASR latency (2 threads) | 146.9 ms | 176.6 ms |

Small was selected for its lower transcription error and better rejection on the evaluated negative samples. These are small experimental datasets, not population-wide accuracy guarantees. Desktop ASR latency excludes the full mobile recognition pipeline.

## Repository structure

```text
android_app/
  lib/
    audio/                Audio bridge
    engine/               Speaker inference and unified coordinator
      quran/              ASR, normalization, matching and dataset
    history/              Local recognition history
    share/                Incoming media flow
    ui/                   Flutter screens
  android/                Native Kotlin and Android integration
  assets/                 Model metadata, Quran corpus, fonts and icon
  test/                   Unit and widget tests
experiments/
  quran_recognition/      Python ASR prototype and evaluation
src/                      Speaker training, audio pipeline and FastAPI demo
scripts/                  Model export, E2E tests and APK build
reports/                  Speaker recognition metrics
static/                   Local web demo
config.json               Dataset and encoder configuration
manifest.csv              Recording manifest
```

## Development setup

### Requirements

- Python 3.11+, FFmpeg and FFprobe available on PATH.
- Flutter with Dart SDK compatible with `^3.14.0`.
- Android SDK, compatible NDK and JDK 17.
- Android ARM64 device (minimum Android API 24 for the configured build, subject to Flutter's minimum SDK).
- Local source recordings for reproducing speaker training.

```powershell
git clone https://github.com/OmarAbouelkheirr/Nabra.git
cd Nabra
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
```

### Prepare speaker models

Configure `audio_root`, reciter paths and the pretrained encoder paths in [config.json](config.json). Obtain the matching CAM++ and ResNet34 ONNX files and place them at the configured paths before training.

```powershell
.\.venv\Scripts\python.exe -m src.manifest
.\.venv\Scripts\python.exe -m src.train_eval
.\.venv\Scripts\python.exe scripts\export_mobile_svm.py
```

Place the compatible speaker ONNX encoders in `android_app/assets/models/campplus.onnx` and `android_app/assets/models/resnet34.onnx`. The export script generates `svm_ovr.bin`.

### Prepare Quran ASR assets

```powershell
.\.venv\Scripts\python.exe experiments\quran_recognition\download_models.py
Copy-Item experiments\quran_recognition\models\small\model.int8.onnx android_app\assets\models\quran_asr\model.int8.onnx
```

Check the downloaded model and tokenizer against [model_manifest.json](android_app/assets/models/quran_asr/model_manifest.json). The Quran JSON, source metadata, tokens and model license are tracked in the repository.

For dataset preparation, transcription and model comparison, see the [Quran experiment instructions](experiments/quran_recognition/README.md).

**Important:** large trained weights, ONNX binaries, native Sherpa ONNX libraries, audio datasets and APKs are intentionally excluded by the repository's ignore rules. A fresh clone is not a complete build-ready asset bundle. Supply the compatible ARM64 Sherpa ONNX native libraries in the vendored Android package as well as the required model files. Original reciter audio is not included, and exact training reproduction requires access to the original dataset. Internet may be required to acquire these development dependencies and assets; installed recognition is designed to run offline.

### Run tests and build Android APK

```powershell
cd android_app
flutter pub get
flutter test
cd ..
.\scripts\build_apk.ps1
```

Use the repository's build script on Windows, especially for paths containing Arabic characters. It handles temporary ASCII drive mapping and SVM export synchronization. Adjust local SDK/JDK paths as needed.

APK output: `android_app/build/app/outputs/flutter-apk/app-release.apk`.

Optional: pass `-Install` to install on a connected device through ADB. The current release configuration uses debug signing; configure production signing before distribution.

### Local web demo (speaker recognition)

```powershell
.\scripts\run_demo.ps1
```

Open http://127.0.0.1:8767. This is the local Python/FastAPI research demo, separate from the Android app's unified offline recognition experience.

## Privacy

Recognition and history are designed to run locally. The main Android manifest requests microphone permission and does not declare INTERNET permission. No remote recognition API or user account is required. Imported and shared media are processed on-device.

## Data sources and attribution

- Quran text: [Tanzil Quran Text](https://tanzil.net/download/), Uthmani v1.1, CC BY 3.0; see [source metadata](android_app/assets/quran/source_metadata.json). The canonical text is preserved separately from internal normalization.
- Quran ASR: [Abdou/quran-asr-small](https://huggingface.co/Abdou/quran-asr-small), MIT; bundled [license](android_app/assets/models/quran_asr/LICENSE).
- Inference: [Sherpa ONNX](https://github.com/k2-fsa/sherpa-onnx), with CAM++ and WeSpeaker pretrained encoders.
- Amiri Quran font: SIL Open Font License 1.1.

Third-party assets retain their own licenses. Review their redistribution requirements before distributing a build.

## Current limitations and next steps

- Recognition is limited to the supported reciter set; unknown-reciter rejection can make mistakes.
- Short or repeated Quran phrases can be ambiguous.
- Expand independent open-set, Quran/non-Quran and real-device evaluation across reciters, Surahs and acoustic conditions.
- Improve recognition of difficult historical and Mujawwad recordings.
- Measure end-to-end Android latency, memory consumption and APK size on representative devices.
- Exact historical recording fingerprinting and iOS support are future work.

---

Built as an applied Machine Learning project connecting signal processing, algorithms, on-device AI, mobile development and software engineering.
