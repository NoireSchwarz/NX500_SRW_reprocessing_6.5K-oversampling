@echo off
where py.exe >nul 2>nul
if errorlevel 1 goto python
py.exe -3 -B "%~dp0nx500_lut_converter.py"
goto finished

:python
where python.exe >nul 2>nul
if errorlevel 1 goto missing
python.exe -B "%~dp0nx500_lut_converter.py"
goto finished

:missing
echo Python 3 is required.

:finished
pause
