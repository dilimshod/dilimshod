@echo off
rem WiFi Hotspot launcher: requests administrator rights and starts the GUI
rem in Windows PowerShell 5.1 (WinRT API is not available in PowerShell 7).
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "SCRIPT=%~dp0WiFiHotspot.ps1"

net session >nul 2>&1
if %errorlevel% neq 0 (
    "%PS%" -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

start "" "%PS%" -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b
