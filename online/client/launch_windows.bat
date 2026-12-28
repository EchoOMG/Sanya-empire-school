@echo off
setlocal
set "GAME_DIR=%~dp0"
if not defined GODOT_EXE set "GODOT_EXE=godot"
"%GODOT_EXE%" --path "%GAME_DIR%" %*
if errorlevel 1 (
  echo.
  echo Godot 4.8 did not start. Install Godot 4.8 stable and make sure "godot" is in PATH,
  echo or set GODOT_EXE to the full path of the Godot executable before running this file.
  pause
)
endlocal
