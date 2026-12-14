@echo off
setlocal
where pwsh.exe >nul 2>nul
if errorlevel 1 (
    echo PowerShell 7 is required to run the report.
    if "%~1"=="" pause
    exit /b 1
)
pwsh.exe -NoLogo -NoProfile -File "%~dp0scripts\Invoke-ManualReport.ps1" %*
set "report_exit_code=%errorlevel%"
if "%~1"=="" pause
exit /b %report_exit_code%
