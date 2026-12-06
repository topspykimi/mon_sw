@echo off
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Monitor-Panel.ps1"
if errorlevel 1 pause
