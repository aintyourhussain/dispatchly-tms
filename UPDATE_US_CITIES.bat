@echo off
setlocal
cd /d "%~dp0"
echo Updating Dispatchly TMS city directory from Every City in the USA and the U.S. Census...
if exist ".venv\Scripts\python.exe" (
  ".venv\Scripts\python.exe" scripts\update_us_cities.py
) else (
  py -3 scripts\update_us_cities.py
)
echo.
echo If a download was blocked, download cities-basic-v2025.csv from:
echo https://www.everycityintheusa.com/data/city-population-csv/
echo Then run: py -3 scripts\update_us_cities.py --source site --site-file cities-basic-v2025.csv
echo Restart Dispatchly TMS when finished.
pause
