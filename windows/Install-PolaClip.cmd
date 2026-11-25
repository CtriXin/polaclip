@echo off
setlocal
title PolaClip Installer
if not exist "%~dp0install.ps1" (
    powershell -NoProfile -WindowStyle Hidden -Command "Add-Type -AssemblyName PresentationFramework; [System.Windows.MessageBox]::Show([string]([char]0x68C0) + [char]0x6D4B + [char]0x5230 + [char]0x60A8 + [char]0x53EF + [char]0x80FD + [char]0x662F + [char]0x76F4 + [char]0x63A5 + [char]0x5728 + ' ZIP ' + [char]0x538B + [char]0x7F29 + [char]0x5305 + [char]0x9884 + [char]0x89C8 + [char]0x7A97 + [char]0x53E3 + [char]0x4E2D + [char]0x53CC + [char]0x51FB + [char]0x8FD0 + [char]0x884C + [char]0x7684 + [char]0x3002 + \"`n`n\" + [char]0x8BF7 + [char]0x5148 + [char]0x53F3 + [char]0x952E + ' PolaClip-Windows.zip ' + [char]0x9009 + [char]0x62E9 + [char]0x300C + [char]0x5168 + [char]0x90E8 + [char]0x89E3 + [char]0x538B + [char]0x7F29 + [char]0x300D + [char]0xFF0C + [char]0x89E3 + [char]0x538B + [char]0x540E + [char]0x518D + [char]0x53CC + [char]0x51FB + ' Install-PolaClip.cmd ' + [char]0x5B89 + [char]0x88C5 + [char]0x3002, 'PolaClip', 'OK', 'Warning') | Out-Null"
    echo [ERROR] Missing install.ps1 next to Install-PolaClip.cmd.
    echo Please RIGHT-CLICK PolaClip-Windows.zip and choose "Extract All" first!
    pause
    exit /b 1
)
echo ==============================================
echo   PolaClip Installer  (no administrator needed)
echo ==============================================
echo.
echo Installing PolaClip and starting it with Windows ...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -AutoStart -RetireClipline
if errorlevel 1 goto failed
echo.
echo ==============================================
echo   [OK] PolaClip is installed and running.
echo   Move pointer to TOP CENTER of screen (or press Ctrl+Alt+P).
echo ==============================================
timeout /t 8 >nul 2>&1 || ping -n 9 127.0.0.1 >nul
exit /b 0

:failed
echo.
echo ==============================================
echo   [FAILED] Installation did not finish.
echo   Read the error above. Make sure you EXTRACTED the
echo   zip first (do not run from inside the zip window).
echo ==============================================
pause
exit /b 1
