@echo off
rem ------------------------------------------------------------------
rem OneTri self-check for the installed package (Windows).
rem Runs the engine self-test and reports OK or FAILED. Read-only:
rem it changes nothing. Note: daslang exits 0 even when the self-test
rem fails, so the log is searched for the RESULT line.
rem ------------------------------------------------------------------
cd /d %~dp0
if not exist "bin\daslang.exe" (
    echo [check.bat] bin\daslang.exe is missing.
    echo Copy it from the official daslang Windows bundle.
    echo See README.md, "Packaging for Windows".
    exit /b 1
)
if not exist "engine\app.das" (
    echo [check.bat] engine\app.das is missing - the package is incomplete.
    exit /b 1
)
if not exist "chat\app.das" (
    echo [check.bat] chat\app.das is missing - the package is incomplete.
    exit /b 1
)
echo [check.bat] running the engine self-test...
bin\daslang.exe engine\app.das -- -selftest > "%TEMP%\onetri_selftest.log" 2>&1
findstr /C:"SELFTEST RESULT OK" "%TEMP%\onetri_selftest.log" >nul
if errorlevel 1 (
    echo [check.bat] SELF-TEST FAILED. Full log: %TEMP%\onetri_selftest.log
    exit /b 1
)
echo [check.bat] running the maze self-test...
bin\daslang.exe maze\app.das -- -selftest > "%TEMP%\onetri_maze_selftest.log" 2>&1
findstr /C:"MZTEST RESULT OK" "%TEMP%\onetri_maze_selftest.log" >nul
if errorlevel 1 (
    echo [check.bat] MAZE SELF-TEST FAILED. Full log: %TEMP%\onetri_maze_selftest.log
    exit /b 1
)
echo [check.bat] running the chat self-test...
bin\daslang.exe chat\app.das -- -selftest > "%TEMP%\onetri_chat_selftest.log" 2>&1
findstr /C:"CHAT SELFTEST RESULT OK" "%TEMP%\onetri_chat_selftest.log" >nul
if errorlevel 1 (
    echo [check.bat] CHAT SELF-TEST FAILED. Full log: %TEMP%\onetri_chat_selftest.log
    exit /b 1
)
echo [check.bat] OK - engine, maze and chat self-tests passed.
exit /b 0
