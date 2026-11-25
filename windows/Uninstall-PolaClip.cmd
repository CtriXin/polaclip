@echo off
setlocal
title PolaClip Uninstaller
if not exist "%~dp0install.ps1" (
    powershell -NoProfile -WindowStyle Hidden -Command "Add-Type -AssemblyName PresentationFramework; [System.Windows.MessageBox]::Show([string]([char]0x8BF7) + [char]0x5148 + [char]0x53F3 + [char]0x952E + ' PolaClip-Windows.zip ' + [char]0x9009 + [char]0x62E9 + [char]0x300C + [char]0x5168 + [char]0x90E8 + [char]0x89E3 + [char]0x538B + [char]0x7F29 + [char]0x300D + [char]0xFF0C + [char]0x89E3 + [char]0x538B + [char]0x540E + [char]0x518D + [char]0x8FD0 + [char]0x884C + ' Uninstall-PolaClip.cmd' + [char]0x3002, 'PolaClip', 'OK', 'Warning') | Out-Null"
    echo [ERROR] Missing install.ps1. Please extract the zip first.
    pause
    exit /b 1
)
echo Removing PolaClip (your settings in %%APPDATA%%\PolaClip are kept) ...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Uninstall
if errorlevel 1 goto failed
echo.
echo [OK] PolaClip has been removed.
timeout /t 6 >nul 2>&1 || ping -n 7 127.0.0.1 >nul
exit /b 0

:failed
echo.
echo [FAILED] Uninstall did not finish. Read the error above.
pause
exit /b 1
