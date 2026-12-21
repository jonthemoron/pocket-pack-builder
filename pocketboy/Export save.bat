@echo off
if "%~1"=="" (
  echo Drop holdmyitems_options.json onto this file. It is in the config folder of your Minecraft profile.
  pause
  exit /b
)
python "%~dp0export_save.py" "%~1"
pause
