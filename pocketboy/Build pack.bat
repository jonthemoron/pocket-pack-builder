@echo off
if "%~1"=="" (
  echo Drop a .gb or .gbc file onto this file. To start from a save, drop its .sav file together with it. Several games go into one pack, to link them.
  pause
  exit /b
)
python "%~dp0build.py" %*
pause
