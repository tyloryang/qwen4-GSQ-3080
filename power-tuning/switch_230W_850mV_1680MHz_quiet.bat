@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restore_gpu_250w_900mv.ps1" -Preset quiet -PauseAtEnd
