@echo off
chcp 65001 >nul
setlocal
rem DSH Tauri offline portable launcher (Windows 10 x64).
rem Runs launch.mjs with the bundled Electron in Node mode: seeds model providers from
rem config\providers.jsonc into %DSH_HOME%\cordis.patch.yml, exports API keys as env vars,
rem grants the runtime ACL Electron needs, then starts the desktop app.
rem
rem   start.bat                 seed config and launch
rem   start.bat --apply-only    seed config only
rem   start.bat --dry-run       print what would be written
rem   start.bat --foreground    run attached to this console (see logs)
rem
rem Data directory defaults to %USERPROFILE%\.dsh; override with DSH_HOME.

set "ROOT=%~dp0"
set "ELECTRON="
for /d %%D in ("%ROOT%runtime\*") do (
  if exist "%%~fD\electron.exe" set "ELECTRON=%%~fD\electron.exe"
)
if not defined ELECTRON (
  echo [DSH Offline] bundled Electron not found under runtime\*\electron.exe - the package looks incomplete.
  if not defined CI pause
  exit /b 1
)
if not exist "%ROOT%deepseek-harness-desktop.exe" (
  echo [DSH Offline] deepseek-harness-desktop.exe not found - the package looks incomplete.
  if not defined CI pause
  exit /b 1
)

set "DSH_PORTABLE_ROOT=%ROOT%"
set "DSH_PORTABLE_BINARY=%ROOT%deepseek-harness-desktop.exe"
set "ELECTRON_RUN_AS_NODE=1"
"%ELECTRON%" "%ROOT%launch.mjs" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" if not defined CI pause
endlocal & exit /b %RC%
