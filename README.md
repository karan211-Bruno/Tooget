# MacRemote & UniversalRemote

**점프 데스크톱(Jump Desktop) 스타일의 '내 화면 해상도 자동 맞춤(HiDPI Retina)'** 기능과 **'한글 입력 시 자모 분리(`ㅎㅏㄴㄱㅡㄹ`) 현상 0% 원천 차단'** 을 구현한 크로스 플랫폼 원격 데스크톱 솔루션입니다.

**macOS, Windows, Ubuntu(Linux), iPadOS, Android** 5대 운영체제의 **모든 상호 연결 조합(5 × 5 = 25가지 모든 방향)** 을 지원합니다.

---

## 핵심 기능

### 1. 한글 자모 분리(`ㅎㅏㄴㄱㅡㄹ`) 100% 원천 차단
* **로컬 IME 우회:** 클라이언트(접속하는 기기)의 로컬 한글 입력기(`NSTextInputClient`, 브라우저 IME, 모바일 자동 조합기)가 먼저 자모를 조합해버리는 현상을 차단합니다.
* **순수 물리 스캔코드(Raw Hardware Scancode) 전송:** 완성형 유니코드 문자열을 전송하지 않고, 물리적 키 위치(`W3C KeyboardEvent.code` 및 `CGKeyCode`, 예: `"KeyG"`=`ㅎ`, `"KeyK"`=`ㅏ`, `"HangulMode"`=`한/영`)만 전송하여 호스트 OS의 순정 입력기가 직접 한글을 조합하도록 합니다.
  * **macOS 호스트:** Quartz `CGEventCreateKeyboardEvent` (`CGKeyCode`) + Carbon `TISSelectInputSource`
  * **Windows 호스트:** Win32 `SendInput` / `KEYEVENTF_SCANCODE` + `VK_HANGUL` (`0x15`)
  * **Ubuntu / Linux 호스트:** X11 하드웨어 Keycode (`xdotool`) + `fcitx5-remote -t` / `ibus` / X11 `Hangul` (`130`)
  * **Android 호스트:** `adb shell input keyevent` 물리 키코드 + `KEYCODE_LANGUAGE_SWITCH` (`204`)
  * **iPad / Android 터치 클라이언트:** 로컬 모바일 IME를 거치지 않고 물리 스캔코드를 직접 쏘는 **내장 하드웨어 2벌식 터치 키보드** 및 외장 블루투스/Magic Keyboard 완벽 지원

### 2. 점프 데스크톱 스타일 '내 화면 해상도에 자동 맞춤'
접속하는 클라이언트 기기(맥북 Retina, 아이패드 프로 11/12.9, 갤럭시 탭/폴드, 윈도우 4K, 우분투 모니터)의 창 크기와 배율(`scaleFactor`)에 맞춰 호스트 해상도와 스트림을 실시간 동기화하고, 연결 종료 시 원래 해상도로 복원합니다.
* **macOS:** `CGConfigureDisplayWithDisplayMode` (히든 HiDPI Retina 모드 자동 탐색)
* **Windows:** Win32 `ChangeDisplaySettingsW` (`DEVMODEW`)
* **Ubuntu:** `xrandr --output <디스플레이> --mode <WxH>`
* **Android:** `adb shell wm size <WxH>`

---

## 폴더 구조

```text
MacRemote/
├── MacRemote.app/                  # macOS 네이티브 앱 번들 (맥북 클라이언트 & 맥미니 호스트 겸용)
├── Package.swift                   # Swift Package 매니페스트 (macOS 14+)
├── Sources/MacRemote/
│   ├── MacRemote.swift             # macOS 네이티브 GUI & Bonjour 자동 탐색
│   ├── InputEngine.swift           # macOS 한글 자모 분리 방지 Raw CGKeyCode 엔진
│   ├── DisplayResolutionManager.swift # macOS HiDPI Retina 해상도 자동 맞춤
│   ├── VideoPipeline.swift         # ScreenCaptureKit + VideoToolbox H.264 60fps 하드웨어 가속
│   ├── RemoteDesktopCanvasView.swift  # 로컬 IME 완전 우회 & IOSurface Zero-Copy GPU 뷰
│   ├── NetworkSession.swift        # TCP NoDelay 패킷 스트림 및 호스트 서버
│   └── RemoteProtocol.swift        # 5대 OS 범용 물리 키코드 매핑 및 프로토콜
└── UniversalRemote/                # Windows / Ubuntu / iPadOS / Android / macOS 통합 엔진
    ├── universal_engine.py         # 5대 OS 하드웨어 스캔코드 주입 및 해상도 컨트롤러
    ├── universal_server.py         # HTTP/WebSocket(8080) + Native TCP(5950) + Android ADB 서버
    ├── web_client.html             # iPad / Android / 데스크톱 PWA 클라이언트 & 역방향 화면 공유 호스트
    ├── desktop_client.py           # Windows / Ubuntu / macOS 독립 데스크톱 앱 클라이언트
    ├── run_windows.bat             # Windows 원클릭 실행 스크립트
    └── run_universal.sh            # Ubuntu / macOS / Android 호스트 원클릭 실행 스크립트
```

---

## 빠른 실행 가이드

### 1. macOS (맥미니 ↔ 맥북)
1. `MacRemote.app`을 실행합니다.
2. **맥미니(호스트):** 상단에서 `🖥 맥미니 호스트 (화면 공유 서버)` 탭을 선택합니다. (`시스템 설정 > 개인정보 보호 및 보안`에서 **화면 녹화** 및 **손쉬운 사용** 권한 허용)
3. **맥북(클라이언트):** `💻 맥북 클라이언트` 탭에서 자동 검색된 맥미니를 선택하거나 IP를 입력해 연결합니다.

### 2. Windows / Ubuntu / macOS 범용 서버 & 클라이언트
* **Windows에서 실행:** `UniversalRemote\run_windows.bat` 더블 클릭 (`1`: 호스트 서버 시작, `2`: 원격지 접속)
* **Ubuntu / macOS에서 실행:**
  ```bash
  # 호스트 서버 시작 (기본 포트: 웹/모바일 8080, 네이티브 TCP 5950)
  ./UniversalRemote/run_universal.sh

  # 데스크톱 클라이언트로 원격지 접속
  ./UniversalRemote/run_universal.sh --connect <호스트IP>
  ```

### 3. iPadOS / Android 접속 및 모바일 간 화면 공유 (iPad ↔ Android ↔ PC)
* **iPad / Android에서 원격 접속:** Safari 또는 Chrome에서 `http://<호스트IP>:8080` 접속 (홈 화면에 추가 시 전체화면 PWA로 동작). 외장 키보드 및 화면 내장 **`⌨️ 터치 키보드`** 로 자모 분리 없이 한글 입력 가능.
* **iPad / Android 화면을 다른 기기로 공유:** 웹 화면 상단의 **`📡 내 화면 공유(호스트 되기)`** 버튼을 누르거나, 안드로이드 기기를 ADB로 연결한 뒤 `./UniversalRemote/run_universal.sh --android-host` 실행.
