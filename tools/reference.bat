@echo off
python "%~dp0tool.py" reference %*
exit /b %errorlevel%
