@echo off
rem What's Locking This File - double-click to start it.
rem Each time, this makes (or refreshes) the What's Locking This File shortcut in this folder and in the Start menu,
rem then starts What's Locking This File from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start What's Locking This File without a console window.
rem The execution-policy bypass applies to What's Locking This File's own run only; no Windows settings are changed.
rem If What's Locking This File doesn't open, run   "What's Locking This File.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Whats-Locking-This-File.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-WhatsLockingThisFileShortcut.ps1" -Launch
if errorlevel 1 pause
