@echo off
rem ------------------------------------------------------------------
rem OneTri - the 2022 triangle game on daslang (desktop package).
rem Layout: bin\onetri.exe (compiled host) + bin\daslang.exe (a
rem sandboxed compatibility alias of the host) + scripts/data.
rem ------------------------------------------------------------------
cd /d %~dp0
if not exist "bin\daslang.exe" (
    echo [run.bat] bin\daslang.exe is missing.
    echo   Restore the complete OneTri package; bin\daslang.exe is the
    echo   sandboxed host compatibility launcher, not a stock SDK file.
    echo.
    pause
    exit /b 1
)
if not exist "engine\app.das" (
    echo [run.bat] engine\app.das is missing - the package is incomplete.
    pause
    exit /b 1
)
if /I "%~1"=="--chat" (
    shift
    bin\daslang.exe chat\app.das -- %*
    exit /b %errorlevel%
)
bin\daslang.exe engine\app.das -- %*
