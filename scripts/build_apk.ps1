param(
    [switch]$ForceExportModel,
    [switch]$Install,
    [string]$DriveLetter = "Q"
)

$ErrorActionPreference = "Stop"
$StartedAt = Get-Date
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $ProjectRoot "android_app"
$VenvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
$JoblibModel = Join-Path $ProjectRoot "models\svm_model.joblib"
$MobileModel = Join-Path $AppDir "assets\models\svm_ovr.bin"
$ExportScript = Join-Path $ProjectRoot "scripts\export_mobile_svm.py"

# 1. Keep svm_ovr.bin in sync with models/svm_model.joblib
if (Test-Path $JoblibModel) {
    $NeedsExport = $ForceExportModel -or (-not (Test-Path $MobileModel)) -or ((Get-Item $JoblibModel).LastWriteTimeUtc -gt (Get-Item $MobileModel).LastWriteTimeUtc)
    if ($NeedsExport) {
        Write-Host "[1/4] Exporting latest SVM model to android_app/assets/models/svm_ovr.bin..."
        if (-not (Test-Path $VenvPython)) {
            throw "Python venv not found at $VenvPython"
        }
        & $VenvPython $ExportScript
        if ($LASTEXITCODE -ne 0) {
            throw "export_mobile_svm.py failed with exit code $LASTEXITCODE"
        }
    } else {
        Write-Host "[1/4] Mobile SVM asset is already up to date."
    }
}

# 2. Pick a free ASCII drive letter for subst (Dart gen_snapshot cannot read Arabic paths on Windows)
$Drive = $DriveLetter.TrimEnd(':')
$CandidateLetters = @($Drive, "Q", "W", "X", "Y", "Z") | Select-Object -Unique
$MappedDrive = $null
foreach ($Letter in $CandidateLetters) {
    if (-not (Test-Path "${Letter}:\")) {
        $MappedDrive = "${Letter}:"
        break
    }
}
if (-not $MappedDrive) {
    throw "No free drive letter available for temporary ASCII subst mapping."
}

# 3. Configure fast mirrors and JDK 17+ (Android Studio JBR)
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"
if (Test-Path "D:\Apps\Android\jbr\bin\java.exe") {
    $env:JAVA_HOME = "D:\Apps\Android\jbr"
}

$AndroidSdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } elseif ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } else { "D:\Apps\AndroidSDK" }
$SdkManager = Join-Path $AndroidSdk "cmdline-tools\latest\bin\sdkmanager.bat"
$NdkRoot = Join-Path $AndroidSdk "ndk"
$InstalledNdks = ""
if (Test-Path $NdkRoot) {
    $InstalledNdks = (Get-ChildItem -Path $NdkRoot -Directory | Select-Object -ExpandProperty Name) -join ","
}

$OriginalLocation = Get-Location
try {
    Write-Host "[2/4] Mapping temporary ASCII drive $MappedDrive -> $ProjectRoot"
    subst $MappedDrive $ProjectRoot
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to map $MappedDrive via subst."
    }

    Set-Location "$MappedDrive\android_app"
    Write-Host "[3/4] Syncing Flutter dependencies (flutter pub get)..."
    flutter pub get
    if ($LASTEXITCODE -ne 0) {
        throw "flutter pub get failed with exit code $LASTEXITCODE"
    }

    Set-Location "$MappedDrive\android_app\android"
    Write-Host "[4/4] Building arm64-v8a Release APK (:app:assembleRelease)..."
    $GradleArgs = @(
        ":app:assembleRelease",
        "-Ptarget-platform=android-arm64",
        "-Ptarget=lib\main.dart",
        "-Pbase-application-name=android.app.Application",
        "-Pdart-obfuscation=false",
        "-Ptrack-widget-creation=true",
        "-Ptree-shake-icons=true",
        "-Penable-hcpp=false",
        "-Pflutter.androidSdkRoot=$AndroidSdk",
        "--console=plain"
    )
    if ($InstalledNdks) {
        $GradleArgs += "-Pflutter.installedNdkVersions=$InstalledNdks"
    }
    if (Test-Path $SdkManager) {
        $GradleArgs += "-Pflutter.sdkManagerPath=$SdkManager"
    }

    & .\gradlew.bat @GradleArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Gradle :app:assembleRelease failed with exit code $LASTEXITCODE"
    }
} finally {
    Set-Location $OriginalLocation
    if (Test-Path "$MappedDrive\") {
        subst $MappedDrive /D | Out-Null
        Write-Host "Unmapped temporary drive $MappedDrive."
    }
}

$ApkPath = Join-Path $AppDir "build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $ApkPath)) {
    throw "Build finished but APK was not found at $ApkPath"
}

$ApkSizeMb = [math]::Round((Get-Item $ApkPath).Length / 1MB, 2)
$ElapsedSec = [math]::Round(((Get-Date) - $StartedAt).TotalSeconds, 1)
Write-Host ""
Write-Host "APK Ready! ($ApkSizeMb MB in ${ElapsedSec}s)"
Write-Host "Path: $ApkPath"

if ($Install) {
    $Adb = Join-Path $AndroidSdk "platform-tools\adb.exe"
    if (-not (Test-Path $Adb)) {
        $Adb = "adb"
    }
    Write-Host "Installing APK via ADB..."
    & $Adb install -r $ApkPath
    if ($LASTEXITCODE -ne 0) {
        throw "adb install failed with exit code $LASTEXITCODE"
    }
}
