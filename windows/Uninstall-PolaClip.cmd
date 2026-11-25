@echo off
setlocal
title PolaClip Uninstaller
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
