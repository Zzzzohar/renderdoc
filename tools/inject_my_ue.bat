@echo off
setlocal EnableDelayedExpansion

REM ============================================================
REM  vgamerenderdoc UE injector
REM
REM  Search order for vgamerenderdoccmd.exe + the runtime dlls:
REM    1. Same directory as this script   (portable / release-package mode)
REM    2. <repo>\x64\Release\              (in-tree dev build, default VS output)
REM    3. <repo>\x64\Development\          (alternate VS configuration)
REM    4. Whatever the user sets via the VGAMERENDERDOC_BIN env var
REM
REM  This means:
REM   - Devs can keep this script in <repo>\tools\ and just run it after a build,
REM     no copying needed.
REM   - Release packages drop the script and the dlls into one folder; the script
REM     finds them in itself first.
REM   - Override possible via env var if neither of the above fits.
REM ============================================================

set "SCRIPT_DIR=%~dp0"

REM --- 1. resolve repo root (script lives at <repo>\tools\inject_my_ue.bat) ---
for %%I in ("%SCRIPT_DIR%..") do set "REPO_ROOT=%%~fI"

set "BIN_DIR="

REM --- search candidates in order ---
call :TryDir "%SCRIPT_DIR%."
if defined BIN_DIR goto BIN_FOUND

if defined VGAMERENDERDOC_BIN call :TryDir "%VGAMERENDERDOC_BIN%"
if defined BIN_DIR goto BIN_FOUND

call :TryDir "%REPO_ROOT%\x64\Release"
if defined BIN_DIR goto BIN_FOUND

call :TryDir "%REPO_ROOT%\x64\Development"
if defined BIN_DIR goto BIN_FOUND

echo.
echo ============================================================
echo  [ERROR] Cannot locate vgamerenderdoccmd.exe.
echo ============================================================
echo.
echo  Looked in:
echo    1. %SCRIPT_DIR%
if defined VGAMERENDERDOC_BIN echo    2. %VGAMERENDERDOC_BIN%   (from VGAMERENDERDOC_BIN env var)
echo    3. %REPO_ROOT%\x64\Release
echo    4. %REPO_ROOT%\x64\Development
echo.
echo  Either build the solution (Release / x64) so x64\Release\ contains
echo  vgamerenderdoccmd.exe and friends, or drop the build outputs next to
echo  this script, or set VGAMERENDERDOC_BIN to the directory holding them.
echo.
pause
exit /b 1

:BIN_FOUND
echo Using binaries from: %BIN_DIR%

set "CFG=%SCRIPT_DIR%game_path.txt"
set "CURRENT="
if exist "%CFG%" set /p CURRENT=<"%CFG%"

:MENU
echo.
echo ============================================================
echo  vgamerenderdoc UE injector
echo ------------------------------------------------------------
if defined CURRENT (
    echo  Current EXE:
    echo    !CURRENT!
) else (
    echo  Current EXE: ^<not set^>
)
echo  Binaries:
echo    %BIN_DIR%
echo ------------------------------------------------------------
echo  [Enter] inject and launch using path above
echo  [1]     type or drag-drop the EXE
echo  [2]     pick the EXE via file dialog
echo  [Q]     quit
echo ============================================================
set "CHOICE="
set /p "CHOICE=Choose (Enter=inject): "

if not defined CHOICE goto CHECK
if /i "!CHOICE!"=="Q" goto END
if "!CHOICE!"=="1" goto MANUAL
if "!CHOICE!"=="2" goto BROWSE
echo Invalid choice
goto MENU

:MANUAL
echo.
echo Type the path or drag the EXE here, then press Enter:
set "INPUT="
set /p "INPUT=^> "
set "INPUT=!INPUT:"=!"
if defined INPUT set "CURRENT=!INPUT!"
goto MENU

:BROWSE
for /f "delims=" %%I in ('powershell -NoProfile -STA -Command "Add-Type -AssemblyName System.Windows.Forms; $f=New-Object System.Windows.Forms.OpenFileDialog; $f.Filter='Executable (*.exe)^|*.exe'; $f.Title='Pick UE shipping EXE'; if($f.ShowDialog() -eq 'OK'){$f.FileName}"') do set "PICKED=%%I"
if defined PICKED set "CURRENT=!PICKED!"
set "PICKED="
goto MENU

:CHECK
if not defined CURRENT (
    echo [ERROR] no EXE selected.
    goto MENU
)
if not exist "!CURRENT!" (
    echo [ERROR] file not found:
    echo    !CURRENT!
    goto MENU
)

>"%CFG%" echo !CURRENT!

for %%F in ("!CURRENT!") do set "GAMEDIR=%%~dpF"
if "!GAMEDIR:~-1!"=="\" set "GAMEDIR=!GAMEDIR:~0,-1!"

cls
echo.
echo ============================================================
echo  Launching with hooks...
echo ------------------------------------------------------------
echo   EXE:      !CURRENT!
echo   GAMEDIR:  !GAMEDIR!
echo   BIN_DIR:  %BIN_DIR%
echo ============================================================
echo.
echo  IMPORTANT: do NOT close this window!
echo  It holds the target-control connection.
echo.
echo  In game press F12 to capture a frame.
echo  Captures saved to %TEMP%\RenderDoc\
echo  Open them in qvgamerenderdoc.exe ^> File ^> Open Capture
echo.
echo ============================================================
echo.

pushd "%BIN_DIR%"
vgamerenderdoccmd.exe capture --wait-for-exit -d "!GAMEDIR!" "!CURRENT!"
set "RC=%ERRORLEVEL%"
popd

echo.
echo ============================================================
echo  Game exited (return code %RC%)
echo ============================================================

:END
pause
endlocal
exit /b 0


REM ---------------- helper: check whether a directory has the required files ----------------
:TryDir
set "_CAND=%~f1"
if not exist "%_CAND%\vgamerenderdoccmd.exe" goto :EOF
if not exist "%_CAND%\vgamerenderdoc.dll" goto :EOF
if not exist "%_CAND%\vgamerenderdocshim64.dll" goto :EOF
set "BIN_DIR=%_CAND%"
goto :EOF
