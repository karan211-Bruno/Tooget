@echo off
chcp 65001 >nul
title UniversalRemote v2.0 Windows Installer
echo ============================================================================
echo   UniversalRemote v2.0 for Windows — 정식 설치 프로그램 (Installer)
echo   • 구글 메일 (@gmail.com) / 애플 메일 (@icloud.com) 기기 자동 연결
echo   • 점프 데스크톱 스타일 내 화면 해상도 자동 맞춤
echo   • 한글 자모 분리 (ㅎㅏㄴㄱㅡㄹ) 0%% 원천 차단
echo ============================================================================
echo.

set "INSTALL_DIR=%LOCALAPPDATA%\Programs\UniversalRemote"
set "SRC_DIR=%~dp0..\UniversalRemote"
if not exist "%SRC_DIR%\universal_server.py" set "SRC_DIR=%~dp0UniversalRemote"
if not exist "%SRC_DIR%\universal_server.py" set "SRC_DIR=%~dp0"

echo [1/4] 설치 폴더 생성 중: "%INSTALL_DIR%"
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"
xcopy /E /I /Y "%SRC_DIR%\*" "%INSTALL_DIR%\" >nul

echo [2/4] 구글 메일 또는 애플 메일 계정 연동 설정 (선택 사항)
set /p USER_EMAIL="연동할 구글 메일(@gmail.com) 또는 애플 메일(@icloud.com) 입력 (건너뛰려면 Enter): "
if not "%USER_EMAIL%"=="" (
    python "%INSTALL_DIR%\universal_server.py" --email "%USER_EMAIL%" --help >nul 2>&1
    python -c "import sys; sys.path.insert(0, r'%INSTALL_DIR%'); from account_discovery import AccountDiscoveryManager; AccountDiscoveryManager().login('google', '%USER_EMAIL%')"
    echo   -^> 계정 등록 완료: %USER_EMAIL%
)

echo [3/4] 바탕화면 및 시작 메뉴 바로가기 아이콘 생성 중...
powershell -NoProfile -Command ^
  "$ws = New-Object -ComObject WScript.Shell; " ^
  "$desktop = [Environment]::GetFolderPath('Desktop'); " ^
  "$startMenu = [Environment]::GetFolderPath('Programs'); " ^
  "$s1 = $ws.CreateShortcut(\"$desktop\UniversalRemote.lnk\"); " ^
  "$s1.TargetPath = \"%INSTALL_DIR%\run_windows.bat\"; " ^
  "$s1.WorkingDirectory = \"%INSTALL_DIR%\"; " ^
  "$s1.Description = \"UniversalRemote (구글/애플 자동 연결 원격 데스크톱)\"; " ^
  "$s1.Save(); " ^
  "$s2 = $ws.CreateShortcut(\"$startMenu\UniversalRemote.lnk\"); " ^
  "$s2.TargetPath = \"%INSTALL_DIR%\run_windows.bat\"; " ^
  "$s2.WorkingDirectory = \"%INSTALL_DIR%\"; " ^
  "$s2.Save();"

echo [4/4] Windows 시작 시 백그라운드 호스트 자동 실행 등록 여부
set /p AUTO_START="컴퓨터 켜질 때 원격 호스트를 자동으로 시작할까요? (Y/N, 기본=Y): "
if /I not "%AUTO_START%"=="N" (
    powershell -NoProfile -Command ^
      "$ws = New-Object -ComObject WScript.Shell; " ^
      "$startup = [Environment]::GetFolderPath('Startup'); " ^
      "$s = $ws.CreateShortcut(\"$startup\UniversalRemoteHost.lnk\"); " ^
      "$s.TargetPath = \"pythonw.exe\"; " ^
      "$s.Arguments = \"`\"%INSTALL_DIR%\universal_server.py`\"\"; " ^
      "$s.WorkingDirectory = \"%INSTALL_DIR%\"; " ^
      "$s.Save();"
    echo   -^> Windows 시작 프로그램에 호스트 자동 실행이 등록되었습니다.
)

echo.
echo ============================================================================
echo   ✅ UniversalRemote v2.0 설치가 완료되었습니다!
echo   바탕화면의 'UniversalRemote' 아이콘을 더블 클릭하여 실행하세요.
echo ============================================================================
pause
