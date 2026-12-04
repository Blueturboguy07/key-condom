@echo off
where python >nul 2>nul || (echo Install Python 3 from python.org first. & pause & exit /b 1)
python "%~dp0keycondom.py" onboard
pause
