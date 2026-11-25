@echo off
setlocal
title PolaClip Installer
echo ==============================================
echo   PolaClip installer  (no administrator needed)
echo ==============================================
echo.
echo Installing PolaClip, starting it with Windows, and retiring the old Clipline if present ...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -AutoStart -RetireClipline
if errorlevel 1 goto failed
echo.
echo ==============================================
echo   [OK] PolaClip is installed and running.
echo   Look for its icon in the system tray, then
echo   Settings ^> Cross-device sync ^> import pairing code.
echo ==============================================
timeout /t 10 >nul 2>&1 || ping -n 11 127.0.0.1 >nul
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
