@echo off
setlocal
cd /d "%~dp0src"
if not exist .dart_tool\package_config.json (
  call flutter pub get
  if errorlevel 1 exit /b 1
)
if not defined LIBSERIALPORT_PATH (
  for /d %%D in ("%~dp0src\build\windows\*\runner\Release" "%~dp0src\build\windows\*\runner\Debug") do (
    if exist "%%D\libserialport.dll" set "LIBSERIALPORT_PATH=%%D\libserialport.dll"
  )
)
call dart --packages=.dart_tool/package_config.json bin/api_server.dart %*
exit /b %errorlevel%
