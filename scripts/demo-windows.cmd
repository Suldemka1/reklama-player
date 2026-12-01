@echo off
setlocal
cd /d "%~dp0.."
powershell -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0build-windows.ps1"
if errorlevel 1 (
  pause
  exit /b 1
)
start "" "build\windows\x64\runner\Release\tvsi-player.exe"
