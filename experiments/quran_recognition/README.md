# Nabra — Offline Quran Surah & Ayah Recognition

Standalone Python prototype, dataset preparation/validation, and evaluation benchmark for Nabra's offline Quran Surah & Ayah recognition engine.

## Architecture

Shared 16 kHz mono PCM audio feeds two logically independent local engines:
1. **Speaker Recognition** (unchanged): CAM++ + ResNet34 (`sherpa-onnx`) → weighted embedding fusion → OvR RBF-SVM.
2. **Quran Passage Recognition**: `Abdou/quran-asr-small` INT8 Conformer-CTC (`sherpa-onnx` `OfflineZipformerCtcModelConfig`) → deterministic 29-letter Uthmani normalization → inverted word/bigram/trigram candidate retrieval → Smith-Waterman local sequence alignment → Ayah range mapping, partial-ayah detection, cross-Surah splitting, ambiguity detection, and non-Quran rejection.

## Selected Production Model

- **Model**: [`Abdou/quran-asr-small`](https://huggingface.co/Abdou/quran-asr-small) (`model.int8.onnx`)
- **License**: MIT
- **Architecture**: Conformer-CTC (33M params, 31-token 29-letter Uthmani vocabulary)
- **Runtime**: Bundled `sherpa_onnx` 2.0.3 (`OfflineZipformerCtcModelConfig`, CPU, 2 threads, Android `arm64-v8a`)
- **Size**: 34.41 MB (`36,081,772` bytes)

## Quran Text Dataset

- **Source**: [Tanzil.net](https://tanzil.net/download/) Uthmani Quran Text (`tanzil-uthmani-1.1`)
- **License**: Creative Commons Attribution 3.0 Unported (CC BY 3.0)
- **Numbering Standard**: Hafs an Asim (Kufi / Medina Mushaf — 114 surahs, 6,236 ayahs)
- **Asset Size**: 1.41 MB (`1,474,403` bytes)
- **SHA-256**: `1f7b235ad2bf8abedcbc1e82ea102d45121fba7213853deb96b99ef38e7330c7`
- **Authentic Display Font**: `AmiriQuran-Regular.ttf` (SIL OFL-1.1, 133.7 KB), used exclusively for Quranic ayah text.

## Reproducing Assets & Evaluation

```powershell
# 1. Download candidate INT8 ONNX models (small + tiny)
.\.venv\Scripts\python.exe experiments\quran_recognition\download_models.py

# 2. Download and validate the Hafs Uthmani Quran dataset
.\.venv\Scripts\python.exe experiments\quran_recognition\prepare_quran_data.py

# 3. Transcribe & match any local audio clip
.\.venv\Scripts\python.exe experiments\quran_recognition\transcribe.py --audio sample.mp3 --model small

# 4. Run full tiny vs small comparison benchmark
.\.venv\Scripts\python.exe experiments\quran_recognition\evaluate.py
```

## Measured Model Comparison (`reports/model_comparison.json`)

| Metric | `quran-asr-tiny` (INT8) | `quran-asr-small` (INT8, Selected) |
|---|---:|---:|
| Model size | 17.98 MB | **34.41 MB** |
| Single-ayah Surah accuracy (16 clips) | 93.8% (15/16; 1:2 flagged ambiguous) | **93.8%** (15/16; 1:2 flagged ambiguous) |
| Single-ayah exact WER / CER | 4.39% / 1.88% | **2.11% / 1.44%** (0.0% on all 16 single ayahs) |
| Multi-ayah Surah accuracy (6 clips) | 100.0% | **100.0%** |
| Ambiguous repeated ayah detection (55:13, 55:16) | 2/2 | **2/2** |
| Basmala + Surah 112 prefix handling | 1/1 | **1/1** |
| Local Nabra 10s Surah 88 clips (14 verified files) | 100.0% (14/14) | **100.0% (14/14)** |
| Negative non-Quran false acceptance (8 clips incl. Adhan) | 12.5% (1/8) | **0.0% (0/8)** |
| Median ASR latency (CPU, 2 threads) | 146.9 ms | **176.6 ms** |
| Mobile `sherpa_onnx` 2.0.3 compatibility | Verified | **Verified** |

## Building the Release APK

```powershell
cd android_app
flutter test
flutter build apk --release
```
