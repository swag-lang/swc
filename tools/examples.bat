@echo off
python "%~dp0tool.py" examples %*
exit /b %errorlevel%
