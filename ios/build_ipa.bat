@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build_ipa.ps1" %*
set "RESULT=%ERRORLEVEL%"
echo.
pause
exit /b %RESULT%
