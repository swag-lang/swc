@echo off
python "%~dp0tool.py" std %*
exit /b %errorlevel%
