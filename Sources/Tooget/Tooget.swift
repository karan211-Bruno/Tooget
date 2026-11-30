import AppKit
import Network
import Foundation

@main
public struct ToogetApp {
    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

public final class AppDelegate: NSObject, NSApplicationDelegate, PacketReceiverDelegate {
    private var window: NSWindow!
    private let hostServer = RemoteHostServer()
    private var clientConnection: PacketConnection?
    private let videoDecoder = HardwareVideoDecoder()
    private var browser: NWBrowser?

    // UI Controls
    private let modeSegmented = NSSegmentedControl(labels: ["💻 클라이언트 (원격 접속)", "🖥 호스트 (화면 공유 서버)"], trackingMode: .selectOne, target: nil, action: nil)
    private let accountButton = NSButton(title: "👤 구글 / 애플 메일 로그인", target: nil, action: nil)
    private let accountDevicesPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let hostAddressField = NSTextField(string: "100.94.154.30")
    private let portField = NSTextField(string: "5950")
    private let connectButton = NSButton(title: "바로 연결", target: nil, action: nil)
    private let autoResolutionCheckbox = NSButton(checkboxWithTitle: "내 해상도에 자동 맞춤", target: nil, action: nil)
    private let hanEngToggleButton = NSButton(title: "🇰🇷/🇺🇸/🇯🇵 한·영·일 (⌘+Space)", target: nil, action: nil)
    private let hotkeySettingsButton = NSButton(title: "⌨️ 핫키 설정", target: nil, action: nil)
    private let statusBadge = NSTextField(labelWithString: "대기 중 • 한/영/일 전환 핫키: 왼쪽 Command + Space (⌘+Space)")
    private let canvasView = RemoteDesktopCanvasView(frame: .zero)
    private let hostLogView = NSTextView()
    private let hostPanel = NSView()

    private var discoveredBonjourEndpoints: [NWBrowser.Result] = []
    private var discoveredAccountPeers: [AccountPeerDevice] = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupWindow()
        setupCallbacks()
        startBonjourBrowser()
        setupAccountDiscovery()

        // Start Jump Desktop Companion Guard (locks local MacBook to English ABC while Jump Desktop is active
        // and maps Left Command + Space to remote Mac mini Korean/English/Japanese input source switch!)
        JumpDesktopCompanion.shared.onStatusChanged = { [weak self] status in
            DispatchQueue.main.async {
                self?.statusBadge.stringValue = status
            }
        }
        JumpDesktopCompanion.shared.start()
        KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()

        // Automatically start the Host Server on port 5950 in the background on launch!
        // That way, as soon as Tooget is running on both Mac mini and MacBook, either device can connect to the other
        // immediately without someone having to manually click the "Host" tab on the remote machine!
        let defaultPort = UInt16(portField.stringValue) ?? 5950
        try? hostServer.start(port: defaultPort)

        let args = CommandLine.arguments
        if args.contains("--host") {
            modeSegmented.selectedSegment = 1
            modeChanged()
        } else if let idx = args.firstIndex(of: "--connect"), idx + 1 < args.count {
            hostAddressField.stringValue = args[idx + 1]
            modeSegmented.selectedSegment = 0
            modeChanged()
            toggleClientConnection()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        KoreanIMESafeInputEngine.shared.restoreClientInputSource()
        hostServer.stop()
        clientConnection?.cancel()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "구글 / 애플 메일 계정 설정...", action: #selector(showAccountLoginDialog), keyEquivalent: "L")
        appMenu.addItem(withTitle: "한/영/일 전환 핫키 설정...", action: #selector(showHotkeySettingsDialog), keyEquivalent: "K")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Tooget 종료 (Cmd+Shift+Q)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "Q")
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    private func setupWindow() {
        let screenRect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let initialRect = NSRect(
            x: screenRect.midX - 660,
            y: screenRect.midY - 430,
            width: 1320,
            height: 860
        )

        window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Tooget v2.0 — 구글/애플 계정 자동 연결 & 해상도 맞춤 & 한글 자모분리 0%"
        window.minSize = NSSize(width: 960, height: 620)
        window.collectionBehavior = [.fullScreenPrimary]

        guard let contentView = window.contentView else { return }

        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        topBar.translatesAutoresizingMaskIntoConstraints = false

        modeSegmented.selectedSegment = 0
        modeSegmented.target = self
        modeSegmented.action = #selector(modeChanged)

        accountButton.bezelStyle = .rounded
        accountButton.target = self
        accountButton.action = #selector(showAccountLoginDialog)

        accountDevicesPopup.addItem(withTitle: "🔗 내 계정 기기 선택...")
        accountDevicesPopup.target = self
        accountDevicesPopup.action = #selector(accountDeviceSelected)
        accountDevicesPopup.widthAnchor.constraint(equalToConstant: 220).isActive = true

        hostAddressField.placeholderString = "IP 또는 호스트"
        hostAddressField.widthAnchor.constraint(equalToConstant: 130).isActive = true

        portField.placeholderString = "포트"
        portField.widthAnchor.constraint(equalToConstant: 52).isActive = true

        connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"
        connectButton.target = self
        connectButton.action = #selector(toggleClientConnection)

        autoResolutionCheckbox.state = .on
        autoResolutionCheckbox.target = self
        autoResolutionCheckbox.action = #selector(syncClientResolutionNow)

        hanEngToggleButton.bezelStyle = .rounded
        hanEngToggleButton.target = self
        hanEngToggleButton.action = #selector(sendRemoteHanEngToggle)

        hotkeySettingsButton.bezelStyle = .rounded
        hotkeySettingsButton.target = self
        hotkeySettingsButton.action = #selector(showHotkeySettingsDialog)

        topBar.addArrangedSubview(modeSegmented)
        topBar.addArrangedSubview(accountButton)
        topBar.addArrangedSubview(accountDevicesPopup)
        topBar.addArrangedSubview(hostAddressField)
        topBar.addArrangedSubview(portField)
        topBar.addArrangedSubview(connectButton)
        topBar.addArrangedSubview(autoResolutionCheckbox)
        topBar.addArrangedSubview(hanEngToggleButton)
        topBar.addArrangedSubview(hotkeySettingsButton)

        let bottomBar = NSView()
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        statusBadge.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        statusBadge.textColor = NSColor.systemGreen
        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(statusBadge)

        canvasView.translatesAutoresizingMaskIntoConstraints = false

        setupHostPanel()
        hostPanel.translatesAutoresizingMaskIntoConstraints = false
        hostPanel.isHidden = true

        contentView.addSubview(topBar)
        contentView.addSubview(canvasView)
        contentView.addSubview(hostPanel)
        contentView.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: contentView.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 46),

            canvasView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            hostPanel.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            hostPanel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            hostPanel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            hostPanel.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 28),

            statusBadge.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            statusBadge.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 14)
        ])

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupHostPanel() {
        hostPanel.wantsLayer = true
        hostPanel.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 1.0).cgColor

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        hostLogView.isEditable = false
        hostLogView.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1.0)
        hostLogView.textColor = NSColor.systemTeal
        hostLogView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        hostLogView.string = """
        ====================================================================
        🖥 Tooget v2.0 호스트 모드 (구글 / 애플 메일 계정 자동 연결 지원)
        ====================================================================
        1. [구글 메일 (@gmail.com) / 애플 메일 (@icloud.com) 자동 연결]
           • 상단 '👤 구글 / 애플 메일 로그인'에서 동일한 이메일로 로그인해 두면,
             맥북, 맥미니, 윈도우, 우분투, 아이패드, 안드로이드 어디서든 IP 입력 없이
             '내 계정 기기 목록'에 자동으로 나타나며 클릭 한 번으로 즉시 연결됩니다!
           • 내부 네트워크(Wi-Fi/LAN)뿐만 아니라 Google Drive / iCloud Drive 클라우드 동기화 및
             Tailscale VPN IP까지 자동으로 탐색하여 외부에서도 바로 접속됩니다.

        2. [한글 자모 분리 0% 원천 차단 & 내 화면 해상도 자동 맞춤]
           • 물리 키보드 스캔코드(Raw CGKeyCode / W3C Physical Code) 직결 방식으로 자모 분리가 없습니다.
           • 접속하는 기기(맥북, 아이패드, 안드로이드, 윈도우, 우분투) 해상도에 맞춰 자동 조절됩니다.
        ====================================================================\n\n
        """
        scroll.documentView = hostLogView
        hostPanel.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: hostPanel.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: hostPanel.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: hostPanel.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: hostPanel.bottomAnchor, constant: -16)
        ])
    }

    // MARK: - Google Mail & Apple Mail Account Login & Auto-Discovery

    private func setupAccountDiscovery() {
        let svc = AccountDiscoveryService.shared

        svc.onAccountChanged = { [weak self] provider, email in
            DispatchQueue.main.async {
                self?.updateAccountButtonTitle(provider: provider, email: email)
            }
        }

        svc.onPeersUpdated = { [weak self] peers in
            DispatchQueue.main.async {
                self?.discoveredAccountPeers = peers
                self?.rebuildDeviceDropdown()
            }
        }

        // If not logged in yet, check if a Google Drive email is already mounted on this Mac and sign in automatically
        if svc.email.isEmpty, let suggested = svc.detectSystemEmailSuggestion() {
            svc.login(provider: suggested.provider, email: suggested.email)
        } else {
            updateAccountButtonTitle(provider: svc.provider, email: svc.email)
            svc.publishAndScanNow()
        }
    }

    private func updateAccountButtonTitle(provider: String, email: String) {
        if email.isEmpty {
            accountButton.title = "👤 구글 / 애플 메일 로그인"
        } else {
            let icon = (provider == "apple") ? "🍎" : "🇬"
            accountButton.title = "\(icon) \(email)"
            statusBadge.stringValue = "계정 연결됨 (\(email)) • 같은 이메일로 로그인된 모든 기기가 자동 탐색됩니다"
        }
    }

    private func rebuildDeviceDropdown() {
        accountDevicesPopup.removeAllItems()
        let acctEmail = AccountDiscoveryService.shared.email
        let totalCount = discoveredAccountPeers.count + discoveredBonjourEndpoints.count
        if acctEmail.isEmpty {
            accountDevicesPopup.addItem(withTitle: "🔗 자동 검색 기기 (\(totalCount)대)")
        } else {
            accountDevicesPopup.addItem(withTitle: "🔗 내 계정 기기 (\(totalCount)대 • \(acctEmail))")
        }

        for peer in discoveredAccountPeers {
            let isSelf = (peer.device_id == AccountDiscoveryService.shared.deviceID)
            let tag = isSelf ? " (이 기기)" : ""
            let icon = (peer.os == "macOS" || peer.os == "Darwin") ? "🖥" : (peer.os == "Windows" ? "🪟" : (peer.os == "Linux" ? "🐧" : "📱"))
            accountDevicesPopup.addItem(withTitle: "\(icon) [계정] \(peer.device_name) — \(peer.primary_ip)\(tag)")
        }

        for res in discoveredBonjourEndpoints {
            if case let .service(name, _, _, _) = res.endpoint {
                accountDevicesPopup.addItem(withTitle: "📡 [로컬] \(name)")
            }
        }
    }

    @objc private func showAccountLoginDialog() {
        let alert = NSAlert()
        alert.messageText = "구글 메일(Google) 또는 애플 메일(Apple ID) 로그인"
        alert.informativeText = "맥미니, 맥북, 윈도우, 우분투, 아이패드, 안드로이드에서 동일한 구글 메일(@gmail.com) 또는 애플 메일(@icloud.com)로 로그인하면 IP 입력 없이 서로 자동으로 찾아 연결됩니다."
        alert.alertStyle = .informational

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 118))

        let providerSeg = NSSegmentedControl(labels: ["🇬 Google 메일 (@gmail.com)", "🍎 Apple 메일 (@icloud.com)"], trackingMode: .selectOne, target: nil, action: nil)
        providerSeg.frame = NSRect(x: 0, y: 84, width: 360, height: 28)
        providerSeg.selectedSegment = (AccountDiscoveryService.shared.provider == "apple") ? 1 : 0

        let emailLabel = NSTextField(labelWithString: "이메일 주소:")
        emailLabel.frame = NSRect(x: 0, y: 48, width: 85, height: 22)

        let emailInput = NSTextField(frame: NSRect(x: 90, y: 46, width: 270, height: 24))
        emailInput.placeholderString = "example@gmail.com 또는 example@icloud.com"
        emailInput.stringValue = AccountDiscoveryService.shared.email
        if emailInput.stringValue.isEmpty, let suggested = AccountDiscoveryService.shared.detectSystemEmailSuggestion() {
            emailInput.stringValue = suggested.email
        }

        let pinLabel = NSTextField(labelWithString: "보안 PIN(선택):")
        pinLabel.frame = NSRect(x: 0, y: 12, width: 85, height: 22)

        let pinInput = NSSecureTextField(frame: NSRect(x: 90, y: 10, width: 270, height: 24))
        pinInput.placeholderString = "기기 간 추가 암호화 비밀번호 (비워두어도 됨)"
        pinInput.stringValue = AccountDiscoveryService.shared.accessCode

        container.addSubview(providerSeg)
        container.addSubview(emailLabel)
        container.addSubview(emailInput)
        container.addSubview(pinLabel)
        container.addSubview(pinInput)

        alert.accessoryView = container
        alert.addButton(withTitle: "로그인 및 기기 자동 연결")
        alert.addButton(withTitle: "취소")
        if !AccountDiscoveryService.shared.email.isEmpty {
            alert.addButton(withTitle: "로그아웃")
        }

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let provider = (providerSeg.selectedSegment == 1) ? "apple" : "google"
            let email = emailInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let pin = pinInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !email.isEmpty {
                AccountDiscoveryService.shared.login(provider: provider, email: email, accessCode: pin)
            }
        } else if response == .alertThirdButtonReturn {
            AccountDiscoveryService.shared.logout()
        }
    }

    @objc private func accountDeviceSelected() {
        let idx = accountDevicesPopup.indexOfSelectedItem - 1
        guard idx >= 0 else { return }

        if idx < discoveredAccountPeers.count {
            let peer = discoveredAccountPeers[idx]
            hostAddressField.stringValue = peer.primary_ip
            portField.stringValue = String(peer.tcp_port)
            let host = NWEndpoint.Host(peer.primary_ip)
            let port = NWEndpoint.Port(rawValue: UInt16(peer.tcp_port)) ?? .init(integerLiteral: 5950)
            connectClient(to: .hostPort(host: host, port: port))
        } else {
            let bIdx = idx - discoveredAccountPeers.count
            guard bIdx >= 0, bIdx < discoveredBonjourEndpoints.count else { return }
            connectClient(to: discoveredBonjourEndpoints[bIdx].endpoint)
        }
    }

    private func setupCallbacks() {
        videoDecoder.onFrameDecoded = { [weak self] pixelBuffer in
            self?.canvasView.displayPixelBuffer(pixelBuffer)
        }

        canvasView.onKeyEvent = { [weak self] keyPayload in
            self?.clientConnection?.sendJSON(type: .keyEvent, value: keyPayload)
        }

        canvasView.onMouseEvent = { [weak self] mousePayload in
            self?.clientConnection?.sendJSON(type: .mouseEvent, value: mousePayload)
        }

        canvasView.onScrollEvent = { [weak self] scrollPayload in
            self?.clientConnection?.sendJSON(type: .scrollEvent, value: scrollPayload)
        }

        canvasView.onResolutionChanged = { [weak self] width, height, scale in
            guard let self = self else { return }
            let matchPhysical = (self.autoResolutionCheckbox.state == .on)
            let req = ResolutionRequestPayload(
                logicalWidth: width,
                logicalHeight: height,
                scaleFactor: scale,
                refreshRate: 60,
                matchHostPhysicalResolution: matchPhysical
            )
            self.clientConnection?.sendJSON(type: .resolutionRequest, value: req)
        }

        hostServer.onStatusLog = { [weak self] message in
            guard let self = self else { return }
            let timestamp = ISO8601DateFormatter().string(from: Date())
            self.hostLogView.string += "[\(timestamp)] \(message)\n"
            self.hostLogView.scrollToEndOfDocument(nil)
            self.statusBadge.stringValue = "호스트 활성 • \(message)"
        }
    }

    private func startBonjourBrowser() {
        let desc = NWBrowser.Descriptor.bonjour(type: "_tooget._tcp", domain: nil)
        let browser = NWBrowser(for: desc, using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.discoveredBonjourEndpoints = Array(results)
                self.rebuildDeviceDropdown()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    @objc private func modeChanged() {
        let isHostMode = (modeSegmented.selectedSegment == 1)
        canvasView.isHidden = isHostMode
        hostPanel.isHidden = !isHostMode

        let clientControls: [NSControl] = [accountDevicesPopup, hostAddressField, connectButton, autoResolutionCheckbox, hanEngToggleButton]
        clientControls.forEach { $0.isHidden = isHostMode }

        if isHostMode {
            clientConnection?.cancel()
            clientConnection = nil
            AccountDiscoveryService.shared.publishAndScanNow()
            statusBadge.stringValue = "호스트 서버 활성 중 (포트: \(portField.stringValue)) • 다른 기기에서 지금 바로 연결할 수 있습니다"
        } else {
            statusBadge.stringValue = "클라이언트 & 백그라운드 호스트 동시 활성 • 내 계정 기기를 선택하거나 '바로 연결'을 누르세요"
        }
    }

    @objc private func toggleClientConnection() {
        if let active = clientConnection {
            active.cancel()
            clientConnection = nil
            connectButton.title = "바로 연결"
            statusBadge.stringValue = "연결 해제됨"
            KoreanIMESafeInputEngine.shared.restoreClientInputSource()
            return
        }

        let host = NWEndpoint.Host(hostAddressField.stringValue.trimmingCharacters(in: .whitespaces))
        let portValue = UInt16(portField.stringValue) ?? 5950
        guard let port = NWEndpoint.Port(rawValue: portValue) else { return }
        connectClient(to: .hostPort(host: host, port: port))
    }

    private func connectClient(to endpoint: NWEndpoint) {
        clientConnection?.cancel()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        let nwConn = NWConnection(to: endpoint, using: params)
        let packetConn = PacketConnection(connection: nwConn)
        packetConn.delegate = self
        clientConnection = packetConn
        packetConn.start()

        connectButton.title = "연결 종료"
        statusBadge.stringValue = "원격 기기 연결 중... (\(endpoint))"
        window.makeFirstResponder(canvasView)
    }

    @objc private func syncClientResolutionNow() {
        canvasView.triggerImmediateResolutionSync()
    }

    @objc private func sendRemoteHanEngToggle() {
        clientConnection?.send(type: .imeSyncRequest, payload: Data())
        window.makeFirstResponder(canvasView)
    }

    @objc private func showHotkeySettingsDialog() {
        let alert = NSAlert()
        alert.messageText = "⌨️ 한 / 영 / 일 글자 전환 핫키(단축키) 설정"
        alert.informativeText = """
        원격 화면에서 글자(한국어 ↔ 영어 ↔ 일본어)를 전환할 핫키를 선택하세요.

        [언어별 직통 핫키 (항상 활성)]
        • Ctrl + Shift + 1 : 🇰🇷 한국어 (2벌식) 바로 전환
        • Ctrl + Shift + 2 : 🇺🇸 영어 (ABC) 바로 전환
        • Ctrl + Shift + 3 (또는 Ctrl+Shift+J) : 🇯🇵 일본어 (히라가나/한자) 바로 전환
        """
        alert.alertStyle = .informational

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28), pullsDown: false)
        let options: [(String, String)] = [
            ("all", "✨ 왼쪽 Command + Space (⌘+Space) 및 모든 한/영/일 핫키 사용 (추천)"),
            ("cmd_space", "⌘ 왼쪽 Command + Space 단독 사용"),
            ("right_cmd", "⌘ 오른쪽 Command 키 단독 탭"),
            ("right_opt", "⌥ 오른쪽 Option (Alt / 한영) 키 단독 탭"),
            ("capslock", "⇪ Caps Lock 키"),
            ("shift_space", "⇧ Shift + Space"),
            ("ctrl_space", "⌃ Control + Space")
        ]
        for (_, title) in options {
            popup.addItem(withTitle: title)
        }
        let current = canvasView.hotkeyMode
        if let idx = options.firstIndex(where: { $0.0 == current }) {
            popup.selectItem(at: idx)
        }

        alert.accessoryView = popup
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")

        if alert.runModal() == .alertFirstButtonReturn {
            let selectedIdx = max(0, popup.indexOfSelectedItem)
            let mode = options[selectedIdx].0
            let title = options[selectedIdx].1
            canvasView.hotkeyMode = mode
            UserDefaults.standard.set(mode, forKey: "ToogetHotkeyMode")
            statusBadge.stringValue = "핫키 설정 완료: \(title)"
        }
        window.makeFirstResponder(canvasView)
    }

    public func connectionStateDidChange(_ state: NWConnection.State) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.statusBadge.stringValue = "연결됨 • 로컬 영문(ABC) 고정 & 원격 Raw CGKeyCode 한글 조합 활성"
                self.window.makeFirstResponder(self.canvasView)
                self.canvasView.triggerImmediateResolutionSync()
            case .failed(let err):
                self.statusBadge.stringValue = "연결 오류: \(err.localizedDescription)"
                self.connectButton.title = "바로 연결"
                self.clientConnection = nil
            case .cancelled:
                self.statusBadge.stringValue = "연결 종료됨"
                self.connectButton.title = "바로 연결"
                self.clientConnection = nil
            default:
                break
            }
        }
    }

    public func didReceivePacket(type: PacketType, payload: Data, from connection: NWConnection) {
        switch type {
        case .videoConfig:
            guard let cfg = try? JSONDecoder().decode(VideoConfigPayload.self, from: payload) else { return }
            videoDecoder.configure(sps: cfg.sps, pps: cfg.pps)

        case .videoFrame:
            videoDecoder.decodeFramePacket(payload)

        case .jpegFrame:
            canvasView.displayEncodedImageFrame(payload)

        case .statusUpdate:
            guard let status = try? JSONDecoder().decode(StatusUpdatePayload.self, from: payload) else { return }
            DispatchQueue.main.async { [weak self] in
                self?.statusBadge.stringValue = "🖥 호스트(\(status.hostPlatform)) 해상도: \(status.hostResolution) | ⌨️ 입력기: \(status.hostInputSource) | \(status.message)"
            }

        default:
            break
        }
    }
}
