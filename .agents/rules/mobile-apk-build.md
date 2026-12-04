---
description: Always build Android release APKs using scripts/build_apk.ps1
---

# Android Release APK Build Rule

Whenever the user asks to build, generate, export, or test an Android APK version of the mobile app (`android_app`, e.g. "هات نسخه", "طلعلي نسخه", "build apk"):

1. **Always run** `.\scripts\build_apk.ps1` from the workspace root (pass `-Install` if the user wants it installed directly on a USB-connected phone via ADB, or `-ForceExportModel` if the model was just retrained).
2. **Do not run** `flutter build apk --release` directly from `D:\الكلية\...`:
   - Dart's AOT `gen_snapshot.exe` on Windows fails on non-ASCII (Arabic) directory paths. `scripts/build_apk.ps1` handles this cleanly via a temporary ASCII `subst` drive mapping and unmaps it automatically in a `finally` block.
   - `scripts/build_apk.ps1` automatically syncs `android_app/assets/models/svm_ovr.bin` from `models/svm_model.joblib` when newer, configures `FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn` and Android Studio's JBR (`JAVA_HOME`), and runs `:app:assembleRelease` directly (avoiding slow AAR `extractReleaseAnnotations` downloads from `dl.google.com`).
3. The built arm64-v8a release APK is output at `android_app/build/app/outputs/flutter-apk/app-release.apk`.
