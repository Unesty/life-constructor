@echo off
rem ------------------------------------------------------------------
rem OneTri - the 2022 triangle game on daslang (desktop package).
rem Layout: bin\daslang.exe + engine\ + game\ + models\ + sounds\.
rem bin\daslang.exe comes from the official daslang Windows bundle
rem (see README.md, "Packaging for Windows").
rem ------------------------------------------------------------------
cd /d %~dp0
if not exist "bin\daslang.exe" (
    echo [run.bat] bin\daslang.exe is missing.
    echo.
    echo   1. Download the daslang Windows bundle:
    echo      https://github.com/GaijinEntertainment/daScript/releases/download/v0.6.5/daslang-bundle-windows-x86_64.zip
    echo   2. Unpack it on disk.
    echo   3. Copy bin\daslang.exe and the DLL files next to it into
    echo      this folder's bin\ directory.
    echo   4. Start run.bat again.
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
