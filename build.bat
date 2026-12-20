@echo off
setlocal EnableExtensions

rem Run this file from any folder. The project root is always the folder of this script.
cd /d "%~dp0"
set "PROJECT_ROOT=%~dp0"

set "WAIT_FOR_KEY=0"
set "ACTION=%~1"
if "%ACTION%"=="" (
    set "ACTION=debug"
    set "WAIT_FOR_KEY=1"
)

rem Prefer FLUTTER_SDK, then the project's known local SDK, then PATH.
set "FLUTTER_CMD="
if defined FLUTTER_SDK if exist "%FLUTTER_SDK%\bin\flutter.bat" set "FLUTTER_CMD=%FLUTTER_SDK%\bin\flutter.bat"
if not defined FLUTTER_CMD if exist "C:\src\flutter\bin\flutter.bat" set "FLUTTER_CMD=C:\src\flutter\bin\flutter.bat"
if not defined FLUTTER_CMD (
    for /f "delims=" %%F in ('where flutter 2^>nul') do if not defined FLUTTER_CMD set "FLUTTER_CMD=%%F"
)

if not defined FLUTTER_CMD (
    echo Flutter SDK was not found.
    echo Set FLUTTER_SDK to your Flutter folder or add Flutter to PATH.
    goto failed
)

if /I "%ACTION%"=="debug" goto build_debug
if /I "%ACTION%"=="release" goto build_release
if /I "%ACTION%"=="split" goto build_split
if /I "%ACTION%"=="install" goto build_install
if /I "%ACTION%"=="install-release" goto build_install_release
if /I "%ACTION%"=="clean" goto build_clean
if /I "%ACTION%"=="help" goto help
if /I "%ACTION%"=="/?" goto help

echo Unknown action: %ACTION%
goto help

:build_debug
echo Building debug APK...
call "%FLUTTER_CMD%" build apk --debug
if errorlevel 1 goto failed
echo.
echo Debug APK:
echo %~dp0build\app\outputs\flutter-apk\app-debug.apk
goto success

:build_release
if exist "%PROJECT_ROOT%android\key.properties" (
    echo Building signed release APK...
) else (
    echo No release keystore found; building an unsigned release APK.
    echo Add android\key.properties and a private keystore to produce a signed APK.
)
call "%FLUTTER_CMD%" build apk --release
if errorlevel 1 goto failed
echo.
echo Release APK:
echo %~dp0build\app\outputs\flutter-apk\app-release.apk
call :print_sha256 "%~dp0build\app\outputs\flutter-apk\app-release.apk"
goto success

:build_split
if exist "%PROJECT_ROOT%android\key.properties" (
    echo Building signed release APKs split by ABI...
) else (
    echo No release keystore found; building unsigned release APKs split by ABI.
    echo Add android\key.properties and a private keystore to produce signed APKs.
)
call "%FLUTTER_CMD%" build apk --release --split-per-abi
if errorlevel 1 goto failed
echo.
echo Split APKs:
echo %~dp0build\app\outputs\flutter-apk\app-*-release.apk
call :print_split_hashes

goto success

:build_install
set "DEVICE_ID=%~2"
if "%DEVICE_ID%"=="" set "DEVICE_ID=emulator-5554"
echo Building debug APK for device %DEVICE_ID%...
call "%FLUTTER_CMD%" build apk --debug
if errorlevel 1 goto failed
call "%FLUTTER_CMD%" install --debug -d "%DEVICE_ID%"
if errorlevel 1 goto failed
echo.
echo Debug APK installed on %DEVICE_ID%.
goto success

:build_install_release
set "DEVICE_ID=%~2"
set "APK_PATH=%~dp0build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
if not exist "%PROJECT_ROOT%android\key.properties" (
    echo A signed release keystore is required for install-release.
    echo Use build.bat release or build.bat split for unsigned build verification,
    echo or add a private android\key.properties and keystore locally.
    goto failed
)
call :find_adb
if not defined ADB_CMD (
    echo Android Debug Bridge ^(adb^) was not found.
    echo Add platform-tools to PATH or set ANDROID_HOME/ANDROID_SDK_ROOT.
    goto failed
)
echo Building arm64 release APK for installation...
call "%FLUTTER_CMD%" build apk --release --split-per-abi
if errorlevel 1 goto failed
if not exist "%APK_PATH%" (
    echo Expected arm64 release APK was not created:
    echo %APK_PATH%
    goto failed
)
if "%DEVICE_ID%"=="" (
    echo Installing %APK_PATH% on the connected device...
    call "%ADB_CMD%" install -r "%APK_PATH%"
) else (
    echo Installing %APK_PATH% on device %DEVICE_ID%...
    call "%ADB_CMD%" -s "%DEVICE_ID%" install -r "%APK_PATH%"
)
if errorlevel 1 goto failed
echo.
echo Release APK installed successfully.
echo APK: %APK_PATH%
call :print_sha256 "%APK_PATH%"
goto success

:build_clean
call "%PROJECT_ROOT%clean.bat"
goto success

:find_adb
set "ADB_CMD="
if defined ANDROID_HOME if exist "%ANDROID_HOME%\platform-tools\adb.exe" set "ADB_CMD=%ANDROID_HOME%\platform-tools\adb.exe"
if not defined ADB_CMD if defined ANDROID_SDK_ROOT if exist "%ANDROID_SDK_ROOT%\platform-tools\adb.exe" set "ADB_CMD=%ANDROID_SDK_ROOT%\platform-tools\adb.exe"
if not defined ADB_CMD (
    for /f "delims=" %%A in ('where adb 2^>nul') do if not defined ADB_CMD set "ADB_CMD=%%A"
)
exit /b 0

:print_sha256
if not exist "%~1" exit /b 0
echo.
echo SHA-256:
certutil -hashfile "%~1" SHA256
exit /b 0

:print_split_hashes
for %%A in ("%PROJECT_ROOT%build\app\outputs\flutter-apk\app-*-release.apk") do if exist "%%~A" (
    echo.
    echo %%~nxA
    certutil -hashfile "%%~A" SHA256
)
exit /b 0

:help
echo Usage:
echo   build.bat                    Build a debug APK ^(default^)
echo   build.bat debug              Build a debug APK
echo   build.bat release            Build a signed APK when configured, otherwise unsigned, and print SHA-256
echo   build.bat split              Build release APKs by ABI ^(signed when configured^) and print SHA-256
echo   build.bat install            Build and install debug APK on emulator-5554
echo   build.bat install ID         Build and install debug APK on device ID
echo   build.bat install-release    Build arm64 release and install on one connected device
echo   build.bat install-release ID Build arm64 release and install on device ID
echo   build.bat clean              Remove Flutter and platform-generated files
exit /b 0

:success
if "%WAIT_FOR_KEY%"=="1" pause
exit /b 0

:failed
echo.
echo Build command failed.
if "%WAIT_FOR_KEY%"=="1" pause
exit /b 1
