@echo off
rem Thin wrapper so `cpa ...` works from cmd/pwsh when this directory is on PATH.
powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0cpa.ps1" %*
