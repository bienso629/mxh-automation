@echo off
setlocal enabledelayedexpansion

echo ========================================================
echo  TẠO BẢN CÀI ĐẶT WINDOWS CHO ỨNG DỤNG DIỄN VIÊN MXH
echo ========================================================

cd /d "%~dp0\.."

rem Tự động đọc phiên bản từ pubspec.yaml (vd: version: 1.3.0+3)
set "APP_VERSION=1.3.0"
set "APP_BUILD_NUMBER=3"
for /f "usebackq tokens=1,2 delims=+" %%A in (`powershell -NoProfile -Command "$m = Select-String -Path 'pubspec.yaml' -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?' | Select-Object -First 1; if ($m) { $b = if ($m.Matches[0].Groups[2].Value) { $m.Matches[0].Groups[2].Value } else { '1' }; Write-Output ($m.Matches[0].Groups[1].Value + '+' + $b) }"`) do (
    set "APP_VERSION=%%A"
    set "APP_BUILD_NUMBER=%%B"
)

echo Phiên bản đóng gói: v%APP_VERSION% (build %APP_BUILD_NUMBER%)

echo [1/4] Đang biên dịch Flutter Windows Release (Obfuscated)...
call flutter build windows --release --obfuscate --split-debug-info=build\symbols\windows --dart-define=APP_VERSION=%APP_VERSION% --dart-define=APP_BUILD_NUMBER=%APP_BUILD_NUMBER%

if %ERRORLEVEL% NEQ 0 (
    echo [LỖI] Quá trình build Flutter Windows thất bại!
    echo Vui lòng đảm bảo bạn đang chạy trên Windows và đã cài đặt C++ desktop development trong Visual Studio.
    exit /b %ERRORLEVEL%
)

del /s /q "build\windows\x64\runner\Release\*.pdb" >nul 2>&1

echo Đang nhúng thư viện Visual C++ Runtime (vcruntime140_1.dll, vcruntime140.dll, msvcp140.dll)...
for %%D in (vcruntime140.dll vcruntime140_1.dll msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll msvcp140_codecvt_ids.dll concrt140.dll) do (
    if not exist "build\windows\x64\runner\Release\%%D" (
        if exist "%SystemRoot%\System32\%%D" copy /y "%SystemRoot%\System32\%%D" "build\windows\x64\runner\Release\" >nul
    )
)

set "DIST_DIR=%~dp0..\dist-flutter"
if not exist "%DIST_DIR%" mkdir "%DIST_DIR%"

set "PORTABLE_ZIP=%DIST_DIR%\MXH-Tu-Dong-Portable-Windows-x64-%APP_VERSION%.zip"
echo.
echo [2/4] Đang đóng gói bản Portable ZIP...
powershell -NoProfile -Command "Compress-Archive -Path 'build\windows\x64\runner\Release\*' -DestinationPath '%PORTABLE_ZIP%' -Force"

echo [THÀNH CÔNG] Đã tạo gói Portable tại:
echo %PORTABLE_ZIP%

echo.
echo [3/4] Đang kiểm tra Inno Setup Compiler để tạo file Setup .exe...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0compile_installer.ps1" -AppVersion "%APP_VERSION%" -BuildNumber "%APP_BUILD_NUMBER%"

if defined GDRIVE_REFRESH_TOKEN (
    python "%~dp0upload_to_drive.py"
) else if defined GDRIVE_SERVICE_ACCOUNT_JSON (
    python "%~dp0upload_to_drive.py"
) else if defined GOOGLE_DRIVE_SERVICE_ACCOUNT_JSON (
    python "%~dp0upload_to_drive.py"
) else if exist "%~dp0..\config\gdrive_service_account.json" (
    python "%~dp0upload_to_drive.py"
) else if exist "%~dp0..\config\gdrive_token.json" (
    python "%~dp0upload_to_drive.py"
)

echo.
echo ========================================================
echo  HOÀN TẤT ĐÓNG GÓI CHO WINDOWS (v%APP_VERSION%+%APP_BUILD_NUMBER%)!
echo  Hãy tải tệp Setup/Portable và dist-flutter\version.json
echo  lên thư mục Google Drive phát hành tự động.
echo ========================================================
