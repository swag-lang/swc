@echo off
python "%~dp0tool.py" apps %*
exit /b %errorlevel%
