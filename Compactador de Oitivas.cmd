@echo off
if not exist "%~dp0Compactador.ps1" (
  echo.
  echo Primeiro extraia a pasta: clique no arquivo ZIP com o lado direito
  echo do mouse e escolha "Extrair Tudo". Depois abra este programa de novo.
  echo.
  pause
  exit /b 1
)
if "%~1"=="" goto semvideo
start "Compactador de Oitivas" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Compactador.ps1" -Video "%~1"
exit /b
:semvideo
start "Compactador de Oitivas" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Compactador.ps1"
