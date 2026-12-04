@echo off
setlocal
set ROOT_DIR=%~dp0

if exist "%ROOT_DIR%b2course.exe" (
  "%ROOT_DIR%b2course.exe" serve --open %*
  exit /b %ERRORLEVEL%
)

if exist "%ROOT_DIR%backend\zig-out\bin\b2course.exe" (
  "%ROOT_DIR%backend\zig-out\bin\b2course.exe" serve --open %*
  exit /b %ERRORLEVEL%
)

echo B2Course executable not found. Building backend now...
pushd "%ROOT_DIR%backend"
zig build
if %ERRORLEVEL% NEQ 0 (
  echo Build failed. Please ensure Zig 0.17+ is installed.
  pause
  exit /b 1
)
popd

"%ROOT_DIR%backend\zig-out\bin\b2course.exe" serve --open %*
