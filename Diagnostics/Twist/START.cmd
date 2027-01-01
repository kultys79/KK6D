@echo off
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Kalibracja_Manipulatora.ps1"
if errorlevel 1 pause
