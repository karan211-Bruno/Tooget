@echo off
chcp 65001 >nul
echo ======================================================================
echo UniversalRemote for Windows (Host ^& Client - Zero Korean Jamo Split)
echo ======================================================================
echo [1] Start Windows Host Server (Share this Windows PC to Mac/iPad/Android/Ubuntu/Win)
echo [2] Connect as Client to Remote Host (Mac mini / Windows / Ubuntu / iPad / Android)
echo ======================================================================
set /p choice="Select mode (1 or 2, default=1): "
if "%choice%"=="2" (
    set /p target_ip="Enter Remote Host IP: "
    python "%~dp0desktop_client.py" %target_ip%
) else (
    python "%~dp0universal_server.py"
)
pause
