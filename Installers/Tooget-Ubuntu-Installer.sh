#!/usr/bin/env bash
set -e

echo "============================================================================"
echo "  Tooget v2.0 for Ubuntu / Linux — 정식 설치 프로그램 (Installer)"
echo "  • 구글 메일 (@gmail.com) / 애플 메일 (@icloud.com) 기기 자동 연결"
echo "  • 점프 데스크톱 스타일 내 화면 해상도 자동 맞춤 (xrandr)"
echo "  • 한글 자모 분리 (ㅎㅏㄴㄱㅡㄹ) 0% 원천 차단 (X11/IBus/Fcitx5 스캔코드 직결)"
echo "============================================================================"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -d "$SCRIPT_DIR/../ToogetCore" ]; then
    SRC_DIR="$SCRIPT_DIR/../ToogetCore"
elif [ -d "$SCRIPT_DIR/ToogetCore" ]; then
    SRC_DIR="$SCRIPT_DIR/ToogetCore"
else
    SRC_DIR="$SCRIPT_DIR"
fi

INSTALL_DIR="$HOME/.local/share/tooget"
BIN_DIR="$HOME/.local/bin"
APP_DIR="$HOME/.local/share/applications"
SYSTEMD_DIR="$HOME/.config/systemd/user"

echo "[1/4] 필수 패키지 확인 및 설치 폴더($INSTALL_DIR) 복사 중..."
mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$APP_DIR" "$SYSTEMD_DIR"
cp -R "$SRC_DIR/"* "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/"*.py "$INSTALL_DIR/"*.sh

cat << 'EOF' > "$BIN_DIR/tooget"
#!/usr/bin/env bash
exec "$HOME/.local/share/tooget/run_tooget.sh" "$@"
EOF
chmod +x "$BIN_DIR/tooget"

echo "[2/4] Ubuntu 애플리케이션 런처(Tooget 아이콘) 등록 중..."
cat << EOF > "$APP_DIR/tooget.desktop"
[Desktop Entry]
Name=Tooget
Comment=Tooget — 구글/애플 계정 자동 연결 & 한글 자모분리 0% 원격 데스크톱
Exec=$INSTALL_DIR/run_tooget.sh --connect 127.0.0.1
Icon=$INSTALL_DIR/tooget.png
Terminal=false
Type=Application
Categories=Network;RemoteAccess;
StartupNotify=true
EOF

echo "[3/4] systemd 유저 백그라운드 호스트 서비스(tooget-host.service) 생성 중..."
cat << EOF > "$SYSTEMD_DIR/tooget-host.service"
[Unit]
Description=Tooget Host Server (Zero Korean Jamo Separation)
After=network.target graphical-session.target

[Service]
Type=simple
ExecStart=/usr/bin/env python3 $INSTALL_DIR/tooget_server.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF

if [ -n "$1" ] && [[ "$1" == *"@"* ]]; then
    echo "[4/4] 계정 자동 로그인 설정 중: $1"
    python3 -c "import sys; sys.path.insert(0, '$INSTALL_DIR'); from account_discovery import AccountDiscoveryManager; AccountDiscoveryManager().login('google', '$1')"
else
    echo "[4/4] 설치 완료 후 웹 UI(http://localhost:8080) 또는 'tooget --email 내이메일'로 로그인할 수 있습니다."
fi

if command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user enable --now tooget-host.service >/dev/null 2>&1 || true
fi

echo ""
echo "============================================================================"
echo "  ✅ Tooget v2.0 설치 완료!"
echo "  • 실행 명령: tooget (또는 앱 목록에서 Tooget 클릭)"
echo "  • 원격 접속: tooget --connect <상대방IP>"
echo "============================================================================"
