@echo off
title AfyaMkononi showcase
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-Showcase.ps1" %*
if errorlevel 1 (
  echo.
  echo   Something went wrong. Send a photo of this window to Claude.
  pause
) else (
  timeout /t 4 >nul
)
