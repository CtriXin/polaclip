# One-click, user-space install of PolaClip. No administrator rights needed.
#   install  : builds if needed, copies to %LOCALAPPDATA%\PolaClip, adds Start Menu shortcut, launches.
#   -AutoStart : also start with Windows (HKCU Run key).
#   -Uninstall : stop, remove the install dir, shortcut and Run key. Settings in %APPDATA%\PolaClip are kept
#                unless -Purge is given.
#   -RetireClipline : safely take the old Clipline / Pegline out of service (see Retire-OldClipline below):
#                stop the process, drop its Run value, MOVE (never delete) its %LOCALAPPDATA% folder into
#                %TEMP%\trash-clipline-retired-<timestamp>\. Its settings in %APPDATA% are never touched.
# Without -RetireClipline this script never touches Clipline / Pegline (different folder, exe, mutex, settings, Run value).
# Messages are ASCII on purpose: Windows PowerShell 5.1 misreads BOM-less UTF-8 scripts on Chinese (GBK) systems.
param(
  [switch]$AutoStart,
  [switch]$Uninstall,
  [switch]$Purge,
  [switch]$NoLaunch,
  [switch]$RetireClipline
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
    if (-not $_.WaitForExit(1500)) {
      try { $_ | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
      try { $_.WaitForExit(3000) | Out-Null } catch {}
    }
  }
  Start-Sleep -Milliseconds 350
}

function Retire-OldClipline {
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
  $trash = Join-Path $env:TEMP ("trash-clipline-retired-" + $stamp)
  $retired = 0
  foreach ($name in @("Clipline", "Pegline")) {
    # 1. Stop a running copy (polite close first, then force as the last resort).
    Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object {
      Write-Host "Stopping $name (pid $($_.Id)) ..."
      try { $_.CloseMainWindow() | Out-Null } catch {}
      if (-not $_.WaitForExit(2000)) { try { $_ | Stop-Process -Force } catch {} }
    }
    # 2. Remove its start-with-Windows entry (only the value named exactly Clipline / Pegline).
    $prop = Get-ItemProperty -Path $runKey -Name $name -ErrorAction SilentlyContinue
    if ($prop -ne $null) {
      Remove-ItemProperty -Path $runKey -Name $name -ErrorAction SilentlyContinue
      Write-Host "Removed autostart entry '$name'."
      $retired++
    }
    # 3. Move (never delete) its program folder out of the way. %APPDATA% settings are left alone.
    $dir = Join-Path $env:LOCALAPPDATA $name
    if (Test-Path -LiteralPath $dir) {
      Start-Sleep -Milliseconds 400
      try {
        New-Item -ItemType Directory -Force $trash | Out-Null
        Move-Item -LiteralPath $dir -Destination (Join-Path $trash $name)
        Write-Host "Moved $dir -> $trash\$name"
        $retired++
      } catch {
        Write-Host "WARNING: could not move $dir ($($_.Exception.Message)). It was left in place; nothing was deleted."
      }
    }
  }
  if ($retired -eq 0) { Write-Host "No old Clipline / Pegline found - nothing to retire." }
  else { Write-Host "Old Clipline retired. Its settings in %APPDATA% were not touched; the moved folder is in $trash (safe to delete later)." }
}

if ($Uninstall) {
  Stop-PolaClip
  Remove-ItemProperty -Path $runKey -Name "PolaClip" -ErrorAction SilentlyContinue
  if (Test-Path $lnk) { Remove-Item -LiteralPath $lnk -Force }
  if (Test-Path $installDir) { Remove-Item -LiteralPath $installDir -Recurse -Force }
  if ($Purge -and (Test-Path $configDir)) {
    # Vault v2 safety: never hard-delete the settings/vault folder. Move it into a
    # timestamped %TEMP% trash folder so pinboard2.dat / pinboard.dat / .bak* survive.
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $trash = Join-Path $env:TEMP ("trash-polaclip-" + $stamp)
    try {
      New-Item -ItemType Directory -Force $trash | Out-Null
      Move-Item -LiteralPath $configDir -Destination (Join-Path $trash "PolaClip")
      Write-Host "Moved settings/vault $configDir -> $trash\PolaClip (nothing was deleted; safe to remove later)."
    } catch {
      Write-Host "WARNING: could not move $configDir ($($_.Exception.Message)). It was left in place; nothing was deleted."
    }
  }
  Write-Host "PolaClip removed. (Settings kept in $configDir unless -Purge.)"
  return
}

if ($RetireClipline) { Retire-OldClipline }

# 1. Always compile fresh from src\*.cs when sources are present (zip extraction timestamps may be older than a cached exe).
$built = Join-Path $PSScriptRoot "build\PolaClip.exe"
if ((Test-Path (Join-Path $PSScriptRoot "build.ps1")) -and (Test-Path (Join-Path $PSScriptRoot "src"))) {
  Write-Host "Building PolaClip.exe ..."
  & (Join-Path $PSScriptRoot "build.ps1")
} elseif (-not (Test-Path $built)) {
  throw "Neither src\ nor build\PolaClip.exe found next to install.ps1"
}

# 2. Copy into the per-user install dir (stopping a running copy first, with brief retry for Windows file lock release).
Stop-PolaClip
New-Item -ItemType Directory -Force $installDir | Out-Null
$copied = $false
for ($i = 0; $i -lt 6; $i++) {
  try {
    Copy-Item $built $exe -Force
    $copied = $true
    break
  } catch {
    Stop-PolaClip
    Start-Sleep -Milliseconds 300
  }
}
if (-not $copied) { Copy-Item $built $exe -Force }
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
Write-Host "Settings:  $configDir   |  Mutex: Local\PolaClipSingleInstance"
if (-not $NoLaunch) { Start-Process $exe -ArgumentList "--settings" }
