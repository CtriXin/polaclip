# One-click, user-space install of PolaClip. No administrator rights needed.
#   install  : builds if needed, copies to %LOCALAPPDATA%\PolaClip, adds Start Menu shortcut, launches.
#   -AutoStart : also start with Windows (HKCU Run key).
#   -Uninstall : stop, remove the install dir, shortcut and Run key. Settings in %APPDATA%\PolaClip are kept
#                unless -Purge is given.
# Never touches Clipline / Pegline (different folder, exe name, mutex, settings and Run value).
param(
  [switch]$AutoStart,
  [switch]$Uninstall,
  [switch]$Purge,
  [switch]$NoLaunch
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$installDir = Join-Path $env:LOCALAPPDATA "PolaClip"
$configDir  = Join-Path $env:APPDATA "PolaClip"
$exe        = Join-Path $installDir "PolaClip.exe"
$lnk        = Join-Path ([Environment]::GetFolderPath("Programs")) "PolaClip.lnk"
$runKey     = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"

function Stop-PolaClip {
  Get-Process -Name PolaClip -ErrorAction SilentlyContinue | ForEach-Object {
    try { $_.CloseMainWindow() | Out-Null } catch {}
    if (-not $_.WaitForExit(1500)) { $_ | Stop-Process -Force }
  }
}

if ($Uninstall) {
  Stop-PolaClip
  Remove-ItemProperty -Path $runKey -Name "PolaClip" -ErrorAction SilentlyContinue
  if (Test-Path $lnk) { Remove-Item -LiteralPath $lnk -Force }
  if (Test-Path $installDir) { Remove-Item -LiteralPath $installDir -Recurse -Force }
  if ($Purge -and (Test-Path $configDir)) { Remove-Item -LiteralPath $configDir -Recurse -Force }
  Write-Host "PolaClip removed. (Settings kept in $configDir unless -Purge.)"
  return
}

# 1. Build when there is no fresh binary next to this script.
$built = Join-Path $PSScriptRoot "build\PolaClip.exe"
$newest = (Get-ChildItem (Join-Path $PSScriptRoot "src\*.cs") | Measure-Object LastWriteTime -Maximum).Maximum
if (-not (Test-Path $built) -or (Get-Item $built).LastWriteTime -lt $newest) {
  Write-Host "Building PolaClip.exe ..."
  & (Join-Path $PSScriptRoot "build.ps1")
}

# 2. Copy into the per-user install dir (stopping a running copy first).
Stop-PolaClip
New-Item -ItemType Directory -Force $installDir | Out-Null
Copy-Item $built $exe -Force
Copy-Item (Join-Path $PSScriptRoot "assets\PolaClip.ico") (Join-Path $installDir "PolaClip.ico") -Force

# 3. Start Menu shortcut (per user).
$sh = New-Object -ComObject WScript.Shell
$s = $sh.CreateShortcut($lnk)
$s.TargetPath = $exe
$s.WorkingDirectory = $installDir
$s.IconLocation = (Join-Path $installDir "PolaClip.ico")
$s.Description = "PolaClip - Polaroid clipboard drawer"
$s.Save()

# 4. Optional: start with Windows.
if ($AutoStart) {
  New-Item -Path $runKey -Force | Out-Null
  Set-ItemProperty -Path $runKey -Name "PolaClip" -Value ('"' + $exe + '"')
}

Write-Host "Installed to $installDir"
Write-Host "Settings:  $configDir   |  Mutex: Global\PolaClipSingleInstance"
if (-not $NoLaunch) { Start-Process $exe }
