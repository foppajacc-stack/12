@echo off
rem Double-click launcher for the PentAGI Windows installer.
rem Any arguments are passed through, for example: install-pentagi.cmd -WithGraphiti -SkipTests
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0pentagi.ps1" -Action install %*
set EXITCODE=%ERRORLEVEL%
if "%EXITCODE%"=="3010" echo. & echo Restart Windows, then run this file again to finish the installation.
echo.
pause
exit /b %EXITCODE%
