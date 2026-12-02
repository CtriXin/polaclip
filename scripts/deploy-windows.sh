#!/usr/bin/env bash
# Zero-prompt Windows build & Session-1 hot-deploy on xin-pc via passwordless SSH.
# Relies on local ~/.ssh/config alias `xin-pc` (or `win`) over Tailscale.
# Never deletes %APPDATA%\PolaClip settings/vault; backs up previous PolaClip.exe before swap.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST="${POLACLIP_WIN_HOST:-xin-pc}"
BUILD_ONLY=0
NO_LAUNCH=0
AUTOSTART=0

for arg in "$@"; do
  case "$arg" in
    --build-only) BUILD_ONLY=1 ;;
    --no-launch) NO_LAUNCH=1 ;;
    --autostart) AUTOSTART=1 ;;
    --host=*) HOST="${arg#--host=}" ;;
    -h|--help)
      echo "Usage: $0 [--build-only] [--no-launch] [--autostart] [--host=xin-pc]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

TS="$(date +%Y%m%d-%H%M%S)"
WIN_STAGE_NAME="polaclip-win-stage-${TS}"

echo "==> Checking passwordless SSH to ${HOST}..."
ssh -o BatchMode=yes -o ConnectTimeout=5 "${HOST}" "hostname && whoami"

echo "==> Packaging windows/ sources..."
TMP_ZIP="/tmp/${WIN_STAGE_NAME}.zip"
(
  cd "${REPO_ROOT}"
  zip -q -r "${TMP_ZIP}" windows \
    -x 'windows/build/*' 'windows/.DS_Store' 'windows/*/.DS_Store'
)

echo "==> Uploading zip to ${HOST}..."
scp -o BatchMode=yes "${TMP_ZIP}" "${HOST}:${WIN_STAGE_NAME}.zip"
rm -f "${TMP_ZIP}"

echo "==> Building (and hot-deploying) on ${HOST}..."
ssh -o BatchMode=yes "${HOST}" "powershell -NoProfile -ExecutionPolicy Bypass -Command \"
\$ErrorActionPreference = 'Stop'
\$zip = Join-Path \$env:USERPROFILE '${WIN_STAGE_NAME}.zip'
\$stage = Join-Path \$env:TEMP '${WIN_STAGE_NAME}'
if (Test-Path \$stage) { Remove-Item -Recurse -Force \$stage }
Expand-Archive -Path \$zip -DestinationPath \$stage -Force
Remove-Item -Force \$zip
\$winDir = Join-Path \$stage 'windows'
Set-Location \$winDir
& (Join-Path \$winDir 'build.ps1')
\$builtExe = Join-Path \$winDir 'build\PolaClip.exe'
if (-not (Test-Path \$builtExe)) { throw 'build.ps1 did not produce build\\PolaClip.exe' }
\$builtHash = (Get-FileHash -Algorithm SHA256 \$builtExe).Hash
Write-Host ('BUILT_SHA256=' + \$builtHash)

if (${BUILD_ONLY} -eq 1) {
  Copy-Item -LiteralPath \$builtExe -Destination (Join-Path \$env:USERPROFILE '${WIN_STAGE_NAME}-PolaClip.exe') -Force
  Write-Host 'BUILD_ONLY_DONE'
  exit 0
}

\$installDir = Join-Path \$env:LOCALAPPDATA 'PolaClip'
\$targetExe = Join-Path \$installDir 'PolaClip.exe'
\$backupDir = Join-Path \$env:TEMP ('polaclip-win-backup-${TS}')
New-Item -ItemType Directory -Force \$installDir | Out-Null

Get-Process -Name PolaClip -ErrorAction SilentlyContinue | ForEach-Object {
  try { \$_.CloseMainWindow() | Out-Null } catch {}
  if (-not \$_.WaitForExit(1500)) {
    try { \$_ | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
    try { \$_.WaitForExit(3000) | Out-Null } catch {}
  }
}
Start-Sleep -Milliseconds 400

if (Test-Path \$targetExe) {
  New-Item -ItemType Directory -Force \$backupDir | Out-Null
  Copy-Item -LiteralPath \$targetExe -Destination (Join-Path \$backupDir 'PolaClip.exe') -Force
}

Copy-Item -LiteralPath \$builtExe -Destination \$targetExe -Force
\$icoSrc = Join-Path \$winDir 'assets\PolaClip.ico'
if (Test-Path \$icoSrc) {
  Copy-Item -LiteralPath \$icoSrc -Destination (Join-Path \$installDir 'PolaClip.ico') -Force
}

if (${AUTOSTART} -eq 1) {
  \$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
  Set-ItemProperty -Path \$runKey -Name 'PolaClip' -Value ('\\\"' + \$targetExe + '\\\"')
}

\$installedHash = (Get-FileHash -Algorithm SHA256 \$targetExe).Hash
if (\$installedHash -ne \$builtHash) { throw 'Installed SHA256 mismatch' }
Write-Host ('INSTALLED_SHA256=' + \$installedHash)

if (${NO_LAUNCH} -eq 0) {
  \$taskName = 'PolaClipLaunchOnce_${TS}'
  schtasks /Create /TN \$taskName /TR ('\\\"' + \$targetExe + '\\\"') /SC ONCE /ST 23:59 /RL LIMITED /IT /F | Out-Null
  schtasks /Run /TN \$taskName | Out-Null
  Start-Sleep -Seconds 2
  schtasks /Delete /TN \$taskName /F | Out-Null
  \$proc = Get-Process -Name PolaClip -ErrorAction SilentlyContinue | Select-Object -First 1
  if (\$proc) {
    Write-Host ('LIVE_PID=' + \$proc.Id + ' SESSION=' + \$proc.SessionId)
  } else {
    Write-Host 'WARN: PolaClip process not observed after Session-1 launch (screen may be locked)'
  }
}
\""

if [[ "${BUILD_ONLY}" -eq 1 ]]; then
  mkdir -p "${REPO_ROOT}/windows/build"
  scp -o BatchMode=yes "${HOST}:${WIN_STAGE_NAME}-PolaClip.exe" "${REPO_ROOT}/windows/build/PolaClip.exe"
  ssh -o BatchMode=yes "${HOST}" "powershell -NoProfile -Command \"Remove-Item -Force (Join-Path \$env:USERPROFILE '${WIN_STAGE_NAME}-PolaClip.exe') -ErrorAction SilentlyContinue\""
  ls -lh "${REPO_ROOT}/windows/build/PolaClip.exe"
fi

echo "==> Done: Windows workflow completed on ${HOST}."
