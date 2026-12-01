@echo off
chcp 65001 >nul
setlocal
title my-w10 - Конструктор збірки Windows 10 LTSC

set "ROOT_DIR=%~dp0"
if "%ROOT_DIR:~-1%"=="\" set "ROOT_DIR=%ROOT_DIR:~0,-1%"

powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT_DIR%\start.ps1"
if errorlevel 1 (
    echo.
    echo [ПОМИЛКА] Робота завершилася з кодом %errorlevel%.
    pause
)
endlocal
