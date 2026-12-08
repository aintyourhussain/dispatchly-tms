@echo off
setlocal
cd /d "%~dp0"
if /i "%~1"=="--local" goto local
if not exist ".env.development" (
  echo Restore your private .env.development file. See docs/FINAL_RELEASE.md.
  exit /b 1
)
if not exist ".venv\Scripts\python.exe" (
  echo Set up the Python virtual environment and install requirements. See docs/FINAL_RELEASE.md.
  exit /b 1
)
where npm.cmd >nul 2>&1
if errorlevel 1 (
  echo Install Node.js 22.12 or newer to build the workspace.
  exit /b 1
)
call npm.cmd --prefix frontend ls --depth=0 --silent >nul
if errorlevel 1 (
  call npm.cmd --prefix frontend ci
  if errorlevel 1 exit /b 1
)
call npm.cmd --prefix frontend run build
if errorlevel 1 exit /b 1
".venv\Scripts\python.exe" -m uvicorn app:app --host 127.0.0.1 --env-file .env.development --reload
exit /b %ERRORLEVEL%

:local
echo.
echo ================================================
echo    DISPATCHLY TMS - LOCAL WORKSPACE
 echo ================================================
echo.
if not exist ".venv\Scripts\python.exe" (
  echo Creating Python virtual environment...
  py -3 -m venv .venv
  if errorlevel 1 (
    echo Unable to create venv using py. Trying python...
    python -m venv .venv
  )
)
if not exist ".venv\Scripts\python.exe" (
  echo Python 3.11 or newer is required. Install Python, then retry.
  pause
  exit /b 1
)
echo Installing backend requirements...
".venv\Scripts\python.exe" -m pip install -r requirements.txt
if errorlevel 1 (
  echo Dependency installation failed. Check your internet connection and Python installation.
  pause
  exit /b 1
)
echo.
echo ================================================
echo Open this address in your browser:
echo    http://127.0.0.1:8000
echo ================================================
echo Press CTRL+C here to stop the TMS server.
echo.
".venv\Scripts\python.exe" app.py
pause
