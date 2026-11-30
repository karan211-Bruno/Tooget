# MacRemote & UniversalRemote v2.0

**1) 구글 메일(`@gmail.com`) / 애플 메일(`@icloud.com`) 로그인 시 기기 자동 발견 및 원클릭 연결**, **2) 점프 데스크톱 스타일 '내 화면 해상도 자동 맞춤(HiDPI Retina)'**, **3) '한글 입력 시 자모 분리(`ㅎㅏㄴㄱㅡㄹ`) 현상 0% 원천 차단'** 을 구현한 크로스 플랫폼 원격 데스크톱 및 정식 설치 프로그램 패키지입니다.

**macOS, Windows, Ubuntu(Linux), iPadOS, Android** 5대 운영체제의 **모든 상호 연결 조합(5 × 5 = 25가지 모든 방향)** 을 지원합니다.

---

## 1. 운영체제별 정식 설치 프로그램 (`Installers/`)

각 기기에 맞는 설치 프로그램을 실행하면 애플리케이션 폴더/바탕화면/시작 메뉴 등록 및 백그라운드 호스트 설정이 자동으로 완료됩니다.

| 운영체제 | 설치 프로그램 파일 | 설치 방법 |
| :--- | :--- | :--- |
| **macOS (맥미니 / 맥북)** | `Installers/MacRemote-Installer-v2.0.pkg`<br>`Installers/MacRemote-Installer-v2.0.dmg` | `.pkg` 파일을 더블 클릭하면 macOS 설치 마법사가 `/Applications/MacRemote.app`을 자동 설치합니다. (또는 `.dmg`를 열어 `Applications`로 드래그) |
| **Windows 10 / 11** | `Installers/UniversalRemote-Windows-Installer.bat` | 더블 클릭하면 `%LOCALAPPDATA%\Programs\UniversalRemote`에 자동 설치되고, **바탕화면 & 시작 메뉴 바로가기** 및 **부팅 시 자동 호스트 시작**이 등록됩니다. |
| **Ubuntu / Linux** | `Installers/UniversalRemote-Ubuntu-Installer.sh` | 터미널에서 `./Installers/UniversalRemote-Ubuntu-Installer.sh` 실행 시 앱 런처 아이콘(`UniversalRemote`)과 `systemd` 백그라운드 호스트 서비스가 자동 설치됩니다. |
| **iPadOS / Android** | PWA 앱 설치 (`http://<호스트IP>:8080`) | Safari / Chrome으로 접속 후 상단 **`⬇️ 앱 설치`** 또는 **`홈 화면에 추가`** 를 누르면 전체화면 네이티브 앱으로 설치됩니다. |

---

## 2. 구글 메일 / 애플 메일 로그인으로 자동 연결하는 방법

점프 데스크톱처럼 **IP 주소를 일일이 외우거나 입력할 필요가 없습니다.**

1. 맥미니, 맥북, 윈도우 PC, 우분투, 아이패드, 안드로이드에서 상단의 **`👤 구글 / 애플 메일 로그인`** 버튼을 클릭합니다.
2. 본인의 **Google 이메일(`@gmail.com`)** 또는 **Apple 이메일(`@icloud.com`)** 을 입력하고 로그인합니다. (보안을 위해 기기 간 동일한 PIN 번호를 추가로 설정할 수도 있습니다.)
3. 로그인 즉시:
   * **같은 네트워크(Wi-Fi/LAN):** UDP 브로드캐스트(포트 5952) 및 Bonjour로 1초 이내에 내 기기들이 자동 검색됩니다.
   * **외부 네트워크(집 밖 ↔ 집 안 맥미니):** 마운트된 **Google Drive / iCloud Drive 클라우드 레지스트리** 및 **Tailscale VPN IP(`100.x.x.x`)** 를 자동으로 동기화하여 외부에서도 **`🔗 내 계정 기기`** 목록에 맥미니와 다른 기기들이 자동으로 나타납니다.
4. 드롭다운에서 연결할 기기를 선택하면 즉시 연결됩니다!

---

## 3. 한글 자모 분리(`ㅎㅏㄴㄱㅡㄹ`) 100% 원천 차단 & 해상도 자동 맞춤
* **순수 물리 스캔코드(Raw Hardware Scancode) 직결:** 로컬 기기의 한글 입력기(IME)를 완전히 우회하고 물리적 키 위치(`W3C KeyboardEvent.code` / `CGKeyCode`)만 전송하여 호스트 OS의 순정 입력기가 직접 한글을 조합합니다.
* **점프 데스크톱 스타일 해상도 자동 맞춤:** 접속한 클라이언트(맥북 Retina, 아이패드 프로, 갤럭시 탭, 윈도우, 우분투)의 창 크기와 배율(`scaleFactor`)에 맞춰 호스트 해상도를 실시간 전환하고 연결 종료 시 원래 해상도로 복원합니다.
