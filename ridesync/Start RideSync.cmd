@echo off
setlocal
cd /d "%~dp0server"
node launch.mjs
if errorlevel 1 pause
