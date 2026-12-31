@echo off
setlocal
cd /d "%~dp0"
"%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0convert_hvn.ps1" %*
