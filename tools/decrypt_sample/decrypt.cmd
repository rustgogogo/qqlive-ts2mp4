@echo off
setlocal
cd /d "%~dp0"
if "%~1"=="" (
  echo Usage: decrypt.cmd ^<sample_root_dir^> [DllPath] [OutDir]
  echo Example: decrypt.cmd E:\d86863996167fcb0841548bdd726f27f
  exit /b 1
)
"%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0decrypt_ts.ps1" %*
