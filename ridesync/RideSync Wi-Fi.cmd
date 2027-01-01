@echo off
setlocal
cd /d "%~dp0server"
node launch.mjs --wifi
if errorlevel 1 pause
