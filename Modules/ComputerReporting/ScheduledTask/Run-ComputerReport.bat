@echo off
REM Batch script executed by the ComputerReporting scheduled tasks to run Run-ComputerReport.ps1

echo Starting Run-ComputerReport.ps1 execution...

set "SCRIPT_DIR=%~dp0"
set "LOG_FILE=%SCRIPT_DIR%Run-ComputerReport.log"

cd /d "%SCRIPT_DIR%"

where pwsh.exe >nul 2>&1
if %ERRORLEVEL%==0 (
    set "POWERSHELL_CMD=pwsh.exe"
) else (
    set "POWERSHELL_CMD=powershell.exe"
)

%POWERSHELL_CMD% -ExecutionPolicy Bypass -NoProfile -File "%SCRIPT_DIR%Run-ComputerReport.ps1" > "%LOG_FILE%" 2>&1

if %ERRORLEVEL% neq 0 (
    echo ERROR: Run-ComputerReport.ps1 failed with exit code %ERRORLEVEL%. See %LOG_FILE% for details.
    exit /b %ERRORLEVEL%
) else (
    echo Run-ComputerReport.ps1 completed successfully. See %LOG_FILE% for details.
)

echo Run-ComputerReport execution finished.
