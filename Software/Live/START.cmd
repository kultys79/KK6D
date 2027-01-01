@echo off
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Manipulator_Live.ps1"
if errorlevel 1 pause
