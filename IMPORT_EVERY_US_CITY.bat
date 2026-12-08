@echo off
setlocal
cd /d "%~dp0"
echo Importing 19,483 cities from Every City in the USA (2025 CSV)...
if exist ".venv\Scripts\python.exe" (
  ".venv\Scripts\python.exe" scripts\update_us_cities.py --source site
) else (
  py -3 scripts\update_us_cities.py --source site
)
echo.
echo For extra unincorporated Census-designated places, use UPDATE_US_CITIES.bat instead.
echo Restart Dispatchly TMS after a successful import.
pause
