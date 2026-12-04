$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

$VenvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
if (-not (Test-Path $VenvPython)) {
    Write-Host "Virtual environment not found. Creating .venv..."
    python -m venv .venv
    & $VenvPython -m pip install -r requirements.txt
}

$ModelFile = Join-Path $ProjectRoot "models\svm_model.joblib"
if (-not (Test-Path $ModelFile)) {
    Write-Host "Trained model not found. Running training pipeline..."
    & $VenvPython -m src.train_eval
}

Write-Host "Starting Quran Reader local demo at http://127.0.0.1:8767"
& $VenvPython -m src.app
