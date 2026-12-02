@echo off
cd /d "%~dp0"
where pwsh.exe >nul 2>nul || (echo PowerShell 7 ^(pwsh^) is required.& pause & exit /b 1)
pwsh.exe -NoProfile -File "%~dp0Setup.ps1" %*
set "setupExit=%ERRORLEVEL%"
pause
exit /b %setupExit%
