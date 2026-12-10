@echo off
REM nsw -- Windows command entry
REM
REM Why .cmd instead of a symlink:
REM   Creating symlinks on Windows needs admin rights or Developer Mode,
REM   which normal users do not have. A .cmd wrapper has zero dependencies.
REM
REM This file is the TEMPLATE. install.ps1 (Set-NswCmdWrapper) generates
REM %LOCALAPPDATA%\nsw\bin\nsw.cmd from it, hardcoding NSW_ROOT to the
REM real install directory. Re-run install.ps1 after editing this file.
REM
REM NOTE: keep this file ASCII-only. cmd.exe parses it as ANSI, so non-ASCII
REM comments break the script.

setlocal
REM Running from the repo (not installed): NSW_ROOT is this file's directory
if "%NSW_ROOT%"=="" set "NSW_ROOT=%~dp0"
REM Strip trailing backslash so the path joins cleanly
if "%NSW_ROOT:~-1%"=="\" set "NSW_ROOT=%NSW_ROOT:~0,-1%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%NSW_ROOT%\nsw.ps1" %*
exit /b %ERRORLEVEL%
