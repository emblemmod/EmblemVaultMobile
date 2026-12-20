@echo off
setlocal EnableExtensions

rem Remove Flutter, Gradle, and platform-generated files without touching source,
rem Git metadata, release keystores, or android\key.properties.
cd /d "%~dp0"

set "REMOVED=0"

call :remove_dir "build"
call :remove_dir ".dart_tool"
call :remove_dir "coverage"
call :remove_dir "android\.gradle"
call :remove_dir "android\.cxx"
call :remove_dir "android\app\build"
call :remove_dir "android\build"
call :remove_dir "ios\Flutter\ephemeral"
call :remove_dir "macos\Flutter\ephemeral"
call :remove_dir "linux\flutter\ephemeral"
call :remove_dir "windows\flutter\ephemeral"

call :remove_file ".flutter-plugins"
call :remove_file ".flutter-plugins-dependencies"
call :remove_file ".packages"
call :remove_file "android\local.properties"
call :remove_file "ios\Flutter\Generated.xcconfig"
call :remove_file "ios\Flutter\flutter_export_environment.sh"
call :remove_file "macos\Flutter\Generated.xcconfig"
call :remove_file "macos\Flutter\flutter_export_environment.sh"

if "%REMOVED%"=="0" (
    echo Nothing to clean. The working tree already looks clean.
) else (
    echo.
    echo Generated Flutter and platform files were removed.
    echo Source files, .git, release keystores, and android\key.properties were preserved.
)
exit /b 0

:remove_dir
if not exist "%~1" exit /b 0
echo Removing %~1
rmdir /s /q "%~1"
if not exist "%~1" set /a REMOVED+=1
exit /b 0

:remove_file
if not exist "%~1" exit /b 0
echo Removing %~1
del /f /q "%~1" >nul 2>&1
if not exist "%~1" set /a REMOVED+=1
exit /b 0