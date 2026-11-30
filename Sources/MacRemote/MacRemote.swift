import AppKit
import Network
import Foundation

@main
public struct MacRemoteApp {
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
    private let modeSegmented = NSSegmentedControl(labels: ["💻 맥북 클라이언트 (원격 접속)", "🖥 맥미니 호스트 (화면 공유 서버)"], trackingMode: .selectOne, target: nil, action: nil)
    private let hostAddressField = NSTextField(string: "127.0.0.1")
    private let portField = NSTextField(string: "5950")
    private let connectButton = NSButton(title: "맥미니 연결", target: nil, action: nil)
    private let autoResolutionCheckbox = NSButton(checkboxWithTitle: "내 맥북 해상도/비율에 맥미니 자동 맞춤 (HiDPI Retina)", target: nil, action: nil)
    private let matchNowButton = NSButton(title: "지금 해상도 맞춤", target: nil, action: nil)
    private let hanEngToggleButton = NSButton(title: "한/영 전환 (원격 맥미니)", target: nil, action: nil)
    private let statusBadge = NSTextField(labelWithString: "대기 중 • 한글 자모 분리 방지(Raw CGKeyCode) 준비됨")
    private let canvasView = RemoteDesktopCanvasView(frame: .zero)
    private let hostLogView = NSTextView()
    private let hostPanel = NSView()
    private var discoveredEndpoints: [NWBrowser.Result] = []
    private let bonjourPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupWindow()
        setupCallbacks()
        startBonjourBrowser()

        // Support CLI flags: `--host` to start directly as Mac mini Host, or `--connect <ip>`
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
        appMenu.addItem(withTitle: "MacRemote 종료 (Cmd+Shift+Q)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "Q")
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    private func setupWindow() {
        let screenRect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let initialRect = NSRect(
            x: screenRect.midX - 640,
            y: screenRect.midY - 420,
            width: 1280,
            height: 840
        )

        window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacRemote — 해상도 자동 매칭 & 한글 자모분리 제로(0%) 원격 데스크톱"
        window.minSize = NSSize(width: 900, height: 600)
        window.collectionBehavior = [.fullScreenPrimary]

        guard let contentView = window.contentView else { return }

        // Top Toolbar
        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 10
        topBar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        topBar.translatesAutoresizingMaskIntoConstraints = false

        modeSegmented.selectedSegment = 0
        modeSegmented.target = self
        modeSegmented.action = #selector(modeChanged)

        bonjourPopup.addItem(withTitle: "자동 검색된 맥미니 선택...")
        bonjourPopup.target = self
        bonjourPopup.action = #selector(bonjourSelected)
        bonjourPopup.widthAnchor.constraint(equalToConstant: 190).isActive = true

        hostAddressField.placeholderString = "맥미니 IP 또는 호스트명 (예: 192.168.0.10 / Tailscale IP)"
        hostAddressField.widthAnchor.constraint(equalToConstant: 165).isActive = true

        portField.placeholderString = "포트"
        portField.widthAnchor.constraint(equalToConstant: 58).isActive = true

        connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"
        connectButton.target = self
        connectButton.action = #selector(toggleClientConnection)

        autoResolutionCheckbox.state = .on
        autoResolutionCheckbox.target = self
        autoResolutionCheckbox.action = #selector(syncClientResolutionNow)

        matchNowButton.bezelStyle = .rounded
        matchNowButton.target = self
        matchNowButton.action = #selector(syncClientResolutionNow)

        hanEngToggleButton.bezelStyle = .rounded
        hanEngToggleButton.target = self
        hanEngToggleButton.action = #selector(sendRemoteHanEngToggle)

        topBar.addArrangedSubview(modeSegmented)
        topBar.addArrangedSubview(bonjourPopup)
        topBar.addArrangedSubview(hostAddressField)
        topBar.addArrangedSubview(portField)
        topBar.addArrangedSubview(connectButton)
        topBar.addArrangedSubview(autoResolutionCheckbox)
        topBar.addArrangedSubview(matchNowButton)
        topBar.addArrangedSubview(hanEngToggleButton)

        // Bottom Status Bar
        let bottomBar = NSView()
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        statusBadge.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        statusBadge.textColor = NSColor.systemGreen
        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(statusBadge)

        canvasView.translatesAutoresizingMaskIntoConstraints = false

        // Host Mode Panel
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
        🖥 MacRemote 호스트 모드 (맥미니에서 실행)
        ====================================================================
        1. [한글 자모 분리 원천 차단]
           • 클라이언트(맥북)의 로컬 한글 조합(NSTextInputClient)을 우회하고,
             순수 물리적 키보드 코드(Raw CGKeyCode)와 한/영 전환 신호만 수신합니다.
           • 맥미니의 macOS 순정 한글 입력기가 직접 글자를 조합하므로 자모 분리가 절대 발생하지 않습니다.

        2. [점프 데스크톱 스타일 해상도 & HiDPI 자동 맞춤]
           • 접속한 맥북의 창 크기 및 Retina 배율(2x)에 맞춰 맥미니 해상도와 H.264 60fps 스트림을 실시간 동기화합니다.
           • 연결이 종료되면 맥미니의 원래 해상도로 자동 복구됩니다.

        3. [필요한 macOS 권한 (맥미니)]
           • 시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹화 (ScreenCaptureKit)
           • 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 (CGEvent 키보드/마우스 제어)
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

    // MARK: - Bonjour Auto-Discovery

    private func startBonjourBrowser() {
        let desc = NWBrowser.Descriptor.bonjour(type: "_macremote._tcp", domain: nil)
        let browser = NWBrowser(for: desc, using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.discoveredEndpoints = Array(results)
                self.bonjourPopup.removeAllItems()
                self.bonjourPopup.addItem(withTitle: "자동 검색된 맥미니 (\(results.count)대)")
                for res in results {
                    if case let .service(name, _, _, _) = res.endpoint {
                        self.bonjourPopup.addItem(withTitle: "🖥 \(name)")
                    }
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    @objc private func bonjourSelected() {
        let idx = bonjourPopup.indexOfSelectedItem - 1
        guard idx >= 0, idx < discoveredEndpoints.count else { return }
        let endpoint = discoveredEndpoints[idx].endpoint
        connectClient(to: endpoint)
    }

    // MARK: - Mode Switching & Connection Actions

    @objc private func modeChanged() {
        let isHostMode = (modeSegmented.selectedSegment == 1)
        canvasView.isHidden = isHostMode
        hostPanel.isHidden = !isHostMode

        let clientControls: [NSControl] = [bonjourPopup, hostAddressField, connectButton, autoResolutionCheckbox, matchNowButton, hanEngToggleButton]
        clientControls.forEach { $0.isHidden = isHostMode }

        if isHostMode {
            clientConnection?.cancel()
            clientConnection = nil
            let port = UInt16(portField.stringValue) ?? 5950
            do {
                try hostServer.start(port: port)
            } catch {
                statusBadge.stringValue = "호스트 시작 실패: \(error.localizedDescription)"
            }
        } else {
            hostServer.stop()
            statusBadge.stringValue = "클라이언트 모드 • 맥미니 IP를 입력하거나 자동 검색에서 선택하세요"
        }
    }

    @objc private func toggleClientConnection() {
        if let active = clientConnection {
            active.cancel()
            clientConnection = nil
            connectButton.title = "맥미니 연결"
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
        statusBadge.stringValue = "맥미니 연결 중... (\(endpoint))"
        window.makeFirstResponder(canvasView)
    }

    @objc private func syncClientResolutionNow() {
        canvasView.triggerImmediateResolutionSync()
    }

    @objc private func sendRemoteHanEngToggle() {
        clientConnection?.send(type: .imeSyncRequest, payload: Data())
        window.makeFirstResponder(canvasView)
    }

    // MARK: - Client PacketReceiverDelegate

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
                self.connectButton.title = "맥미니 연결"
                self.clientConnection = nil
            case .cancelled:
                self.statusBadge.stringValue = "연결 종료됨"
                self.connectButton.title = "맥미니 연결"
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
