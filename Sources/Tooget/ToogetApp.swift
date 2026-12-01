import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

/// Defines which local hotkey triggers a remote server language switch while inside a remote desktop window.
public enum LocalTriggerHotkey: String, CaseIterable {
    case leftCmdSpace = "left_cmd_space"
    case rightCmdSolo = "right_cmd_solo"
    case rightOptSolo = "right_opt_solo"
    case capsLock = "caps_lock"
    case shiftSpace = "shift_space"

    public var displayName: String {
        switch self {
        case .leftCmdSpace: return "왼쪽 Command + Space (⌘ + Space)"
        case .rightCmdSolo: return "오른쪽 Command 단독 탭"
        case .rightOptSolo: return "오른쪽 Option (Alt) 단독 탭"
        case .capsLock: return "Caps Lock 키"
        case .shiftSpace: return "Shift + Space (⇧ + Space)"
        }
    }
}

/// Defines which keystroke sequence is sent cleanly to the remote server to switch its language (KR / EN / JP).
public enum RemoteSwitchSignal: String, CaseIterable {
    case ctrlOptSpace = "ctrl_opt_space"
    case ctrlSpace = "ctrl_space"
    case capsLock = "caps_lock"
    case f18Key = "f18_key"

    public var displayName: String {
        switch self {
        case .ctrlOptSpace: return "Control + Option + Space (서버 한·영·일 순환 — 추천)"
        case .ctrlSpace: return "Control + Space (서버 한↔영 전환)"
        case .capsLock: return "Caps Lock (서버 맥 Caps Lock 전환)"
        case .f18Key: return "F18 / 한·영 키"
        }
    }
}

public struct ProtectedApp: Equatable {
    public let bundleID: String
    public let displayName: String
}

/// Tooget — Ultra-Lightweight, Rock-Solid Server-Language-Only Guard for macOS Remote Desktop Apps.
///
/// Works seamlessly with Jump Desktop, RustDesk, macOS Screen Sharing, Parsec, Moonlight, etc.:
/// 1. When a remote desktop screen becomes active, forces local Mac input source to neutral English (ABC)
///    so local Korean/Japanese IME NEVER interferes or splits Hangul Jamo ("ㅎㅏㄴㄱㅡㄹ").
///    Whatever language the remote server is currently in (KR / EN / JP) is followed 100%.
/// 2. When you press Left Command + Space (or your chosen hotkey) inside the remote screen,
///    Tooget intercepts it before local Spotlight/IME sees it and delivers a clean, pure switch signal
///    to the remote server so ONLY the server's language changes!
/// 3. When you switch back to any local Mac app, your previous local language is automatically restored.
@main
public struct ToogetApp {
    public static func main() {
        let app = NSApplication.shared
        let delegate = ToogetMenuBarController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Pure Menu Bar utility (no Dock clutter, zero window crashes)
        app.run()
    }
}

public final class ToogetMenuBarController: NSObject, NSApplicationDelegate {
    private static let syntheticEventTag: Int64 = 0x544F4F47 // "TOOG"
    private static let leftCommandDeviceMask: UInt64 = 0x00000008
    private static let rightCommandDeviceMask: UInt64 = 0x00000010

    private let supportedApps: [ProtectedApp] = [
        ProtectedApp(bundleID: "com.p5sys.jump.mac.viewer", displayName: "Jump Desktop"),
        ProtectedApp(bundleID: "com.carriez.RustDesk", displayName: "RustDesk"),
        ProtectedApp(bundleID: "com.apple.ScreenSharing", displayName: "macOS 화면 공유 (Screen Sharing)"),
        ProtectedApp(bundleID: "tv.parsec.www", displayName: "Parsec"),
        ProtectedApp(bundleID: "com.moonlight-stream.Moonlight", displayName: "Moonlight"),
        ProtectedApp(bundleID: "com.realvnc.vncviewer", displayName: "VNC Viewer"),
        ProtectedApp(bundleID: "com.philandro.anydesk", displayName: "AnyDesk"),
        ProtectedApp(bundleID: "com.teamviewer.TeamViewer", displayName: "TeamViewer")
    ]

    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var eventTap: CFMachPort?
    private var isDefaultTapActive: Bool = false
    private var runLoopSource: CFRunLoopSource?
    private var permissionPollTimer: Timer?

    private var isGuardEnabled: Bool = true
    private var isRemoteAppActive: Bool = false
    private var activeRemoteAppName: String = ""
    private var enabledBundleIDs: Set<String> = []
    private var enabledLocalTriggers: Set<LocalTriggerHotkey> = [.leftCmdSpace, .capsLock]
    private var remoteSignal: RemoteSwitchSignal = .ctrlOptSpace

    private var pendingSoloModifierKeyCode: Int64?
    private var swallowNextSpaceUp: Bool = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        setupStatusBarItem()
        setupWorkspaceAndInputObservers()
        attemptStartEventTap(promptIfNeeded: false)
        writeDiagnosticReport()
        evaluateFrontmostApp()
        rebuildMenu()
    }

    private func writeDiagnosticReport() {
        let listen = CGPreflightListenEventAccess()
        let post = CGPreflightPostEventAccess()
        let ax = AXIsProcessTrusted()
        let listenOnlyTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
            callback: { _, _, e, _ in Unmanaged.passUnretained(e) },
            userInfo: nil
        ) != nil
        let report = "listen=\(listen)\npost=\(post)\nax=\(ax)\ndefaultTap=\(eventTap != nil)\nlistenOnlyTap=\(listenOnlyTap)\n"
        try? report.write(toFile: "/tmp/tooget_diag.txt", atomically: true, encoding: .utf8)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        InputSourceController.shared.leaveRemoteSession()
        stopEventTap()
    }

    // MARK: - Preferences

    private func loadPreferences() {
        if let savedApps = defaults.stringArray(forKey: "ToogetEnabledBundleIDs") {
            enabledBundleIDs = Set(savedApps)
        } else {
            enabledBundleIDs = Set(supportedApps.map { $0.bundleID })
        }

        if let savedTriggers = defaults.stringArray(forKey: "ToogetLocalTriggers") {
            let parsed = Set(savedTriggers.compactMap { LocalTriggerHotkey(rawValue: $0) })
            enabledLocalTriggers = parsed.isEmpty ? [.leftCmdSpace] : parsed
        } else {
            enabledLocalTriggers = [.leftCmdSpace, .capsLock]
        }

        if let savedSignal = defaults.string(forKey: "ToogetRemoteSignal"),
           let parsed = RemoteSwitchSignal(rawValue: savedSignal) {
            remoteSignal = parsed
        } else {
            remoteSignal = .ctrlOptSpace
        }
    }

    private func savePreferences() {
        defaults.set(Array(enabledBundleIDs), forKey: "ToogetEnabledBundleIDs")
        defaults.set(enabledLocalTriggers.map { $0.rawValue }, forKey: "ToogetLocalTriggers")
        defaults.set(remoteSignal.rawValue, forKey: "ToogetRemoteSignal")
    }

    // MARK: - Menu Bar UI

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarTitle()
    }

    private func hasAnyMonitoringReady() -> Bool {
        return eventTap != nil || CGPreflightListenEventAccess()
    }

    private func hasFullInterceptPermission() -> Bool {
        return (eventTap != nil && isDefaultTapActive) || (CGPreflightListenEventAccess() && CGPreflightPostEventAccess()) || AXIsProcessTrusted()
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem?.button else { return }
        if !isGuardEnabled {
            button.title = "Tooget(꺼짐)"
            return
        }
        if isRemoteAppActive {
            button.title = "🟠 Tooget·서버언어"
        } else if hasAnyMonitoringReady() {
            button.title = "Tooget"
        } else {
            button.title = "⚠️ Tooget"
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let listenReady = hasAnyMonitoringReady()
        let fullIntercept = hasFullInterceptPermission()

        // 1. Live Status Header
        let statusTitle: String
        if !isGuardEnabled {
            statusTitle = "⏸ 일시 정지됨"
        } else if isRemoteAppActive {
            statusTitle = "🟢 \(activeRemoteAppName) 활성 — 서버 언어 전용 모드 작동 중"
        } else {
            statusTitle = "⚪ 대기 중 (원격 앱 클릭 시 자동으로 서버 언어만 따름)"
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        menu.addItem(headerItem)

        // 2. macOS 27 Permission Status
        if fullIntercept {
            let permOk = NSMenuItem(title: "✅ 자모분리 방지 + ⌘+Space 가로채기 모두 정상", action: nil, keyEquivalent: "")
            menu.addItem(permOk)
        } else if listenReady {
            let permOk = NSMenuItem(title: "✅ 서버 언어 전용 모드 정상 (입력 모니터링 허용됨)", action: nil, keyEquivalent: "")
            menu.addItem(permOk)
            let tipItem = NSMenuItem(title: "💡 서버 한·영·일 전환: ⌃+Space 또는 ⌃+⌥+Space (Spotlight 충돌 없음)", action: nil, keyEquivalent: "")
            menu.addItem(tipItem)
        } else {
            let permNeeded = NSMenuItem(title: "⚠️ 입력 모니터링 권한 허용하기 (클릭 후 Tooget 켜기)", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            permNeeded.target = self
            menu.addItem(permNeeded)
        }

        menu.addItem(NSMenuItem.separator())

        // 3. Master Toggle
        let toggleGuard = NSMenuItem(
            title: isGuardEnabled ? "✓ 서버 언어 전용 모드 켜짐 (클릭하여 끄기)" : "서버 언어 전용 모드 켜기",
            action: #selector(toggleGuardEnabled),
            keyEquivalent: ""
        )
        toggleGuard.target = self
        menu.addItem(toggleGuard)

        // 4. Local Trigger Hotkey Submenu
        let triggerMenuItem = NSMenuItem(title: "⌨️ 서버 언어 전환 핫키 (내가 누르는 키)", action: nil, keyEquivalent: "")
        let triggerSubmenu = NSMenu()
        for trigger in LocalTriggerHotkey.allCases {
            let item = NSMenuItem(title: trigger.displayName, action: #selector(toggleLocalTrigger(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = trigger.rawValue
            item.state = enabledLocalTriggers.contains(trigger) ? .on : .off
            triggerSubmenu.addItem(item)
        }
        triggerMenuItem.submenu = triggerSubmenu
        menu.addItem(triggerMenuItem)

        // 5. Remote Switch Signal Submenu
        let signalMenuItem = NSMenuItem(title: "📡 서버로 보낼 언어 전환 신호", action: nil, keyEquivalent: "")
        let signalSubmenu = NSMenu()
        for sig in RemoteSwitchSignal.allCases {
            let item = NSMenuItem(title: sig.displayName, action: #selector(selectRemoteSignal(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sig.rawValue
            item.state = (remoteSignal == sig) ? .on : .off
            signalSubmenu.addItem(item)
        }
        signalMenuItem.submenu = signalSubmenu
        menu.addItem(signalMenuItem)

        // 6. Protected Remote Apps Submenu
        let appsMenuItem = NSMenuItem(title: "🖥 보호할 원격 프로그램 목록", action: nil, keyEquivalent: "")
        let appsSubmenu = NSMenu()
        for app in supportedApps {
            let item = NSMenuItem(title: app.displayName, action: #selector(toggleProtectedApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.bundleID
            item.state = enabledBundleIDs.contains(app.bundleID) ? .on : .off
            appsSubmenu.addItem(item)
        }
        appsMenuItem.submenu = appsSubmenu
        menu.addItem(appsMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 7. Launch at Login Toggle
        let launchItem = NSMenuItem(title: "🚀 맥 켜질 때 Tooget 자동 실행", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchItem.target = self
        launchItem.state = isLaunchAgentInstalled() ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Tooget 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateStatusBarTitle()
    }

    // MARK: - Menu Actions

    @objc private func openAccessibilitySettings() {
        _ = CGRequestListenEventAccess()
        _ = CGRequestPostEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleGuardEnabled() {
        isGuardEnabled.toggle()
        if !isGuardEnabled {
            InputSourceController.shared.leaveRemoteSession()
        } else {
            evaluateFrontmostApp()
        }
        rebuildMenu()
    }

    @objc private func toggleLocalTrigger(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let trigger = LocalTriggerHotkey(rawValue: raw) else { return }
        if enabledLocalTriggers.contains(trigger) {
            enabledLocalTriggers.remove(trigger)
        } else {
            enabledLocalTriggers.insert(trigger)
        }
        savePreferences()
        rebuildMenu()
    }

    @objc private func selectRemoteSignal(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let sig = RemoteSwitchSignal(rawValue: raw) else { return }
        remoteSignal = sig
        savePreferences()
        rebuildMenu()
    }

    @objc private func toggleProtectedApp(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        if enabledBundleIDs.contains(bundleID) {
            enabledBundleIDs.remove(bundleID)
        } else {
            enabledBundleIDs.insert(bundleID)
        }
        savePreferences()
        evaluateFrontmostApp()
        rebuildMenu()
    }

    // MARK: - LaunchAgent (Auto-start at Login)

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.tooget.app.plist")
    }

    private func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @objc private func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if isLaunchAgentInstalled() {
            try? fm.removeItem(at: launchAgentURL)
        } else {
            try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>com.tooget.app</string>
                <key>ProgramArguments</key>
                <array>
                    <string>/Applications/Tooget.app/Contents/MacOS/Tooget</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <false/>
            </dict>
            </plist>
            """
            try? plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
        }
        rebuildMenu()
    }

    // MARK: - App Focus & Local IME Neutral Lock (Zero Polling, 100% Event-Driven)

    private func setupWorkspaceAndInputObservers() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.evaluateFrontmostApp()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isGuardEnabled, self.isRemoteAppActive else { return }
            // Keep local client neutral (ABC) so ONLY the remote server's language is ever used!
            InputSourceController.shared.enforceNeutralWhileInRemote()
        }
    }

    private func evaluateFrontmostApp() {
        guard isGuardEnabled else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier else { return }

        let shouldProtect = enabledBundleIDs.contains(bundleID)
        if shouldProtect {
            let changed = !isRemoteAppActive
            isRemoteAppActive = true
            activeRemoteAppName = frontApp.localizedName ?? bundleID
            InputSourceController.shared.enterRemoteSession()
            // Re-enforce neutral ABC shortly after activation so macOS per-document IME restore never overrides it
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self = self, self.isGuardEnabled, self.isRemoteAppActive else { return }
                InputSourceController.shared.enforceNeutralWhileInRemote()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self = self, self.isGuardEnabled, self.isRemoteAppActive else { return }
                InputSourceController.shared.enforceNeutralWhileInRemote()
            }
            if changed { rebuildMenu() }
        } else {
            let changed = isRemoteAppActive
            isRemoteAppActive = false
            activeRemoteAppName = ""
            pendingSoloModifierKeyCode = nil
            swallowNextSpaceUp = false
            InputSourceController.shared.leaveRemoteSession()
            if changed { rebuildMenu() }
        }
    }

    // MARK: - CGEventTap (Left Command + Space -> Clean Remote Server Switch Sequence)

    private func attemptStartEventTap(promptIfNeeded: Bool) {
        if promptIfNeeded {
            if !CGPreflightListenEventAccess() {
                _ = CGRequestListenEventAccess()
            }
            if !CGPreflightPostEventAccess() {
                _ = CGRequestPostEventAccess()
            }
        }

        startEventTap()
        if eventTap != nil {
            permissionPollTimer?.invalidate()
            permissionPollTimer = nil
            rebuildMenu()
        } else if permissionPollTimer == nil {
            // Lightly check until Input Monitoring / PostEvent permission is granted, then stop timer forever!
            permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.startEventTap()
                if self.eventTap != nil {
                    self.permissionPollTimer?.invalidate()
                    self.permissionPollTimer = nil
                    self.rebuildMenu()
                }
            }
        }
    }

    private func startEventTap() {
        guard eventTap == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) |
                   (1 << CGEventType.keyUp.rawValue) |
                   (1 << CGEventType.flagsChanged.rawValue)

        // 1. Try full active tap (.defaultTap) first for Left Command + Space interception
        if let activeTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: toogetEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: toogetEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) {
            isDefaultTapActive = true
            attachEventTap(activeTap)
            return
        }

        // 2. Fallback to .listenOnly tap (works on macOS 27 with Input Monitoring alone!)
        // Keeps local client 100% locked to neutral ABC on every keystroke inside remote apps.
        if let listenTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: toogetEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) {
            isDefaultTapActive = false
            attachEventTap(listenTap)
        }
    }

    private func attachEventTap(_ createdTap: CFMachPort) {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: createdTap, enable: true)
        eventTap = createdTap
        runLoopSource = source
    }

    private func stopEventTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
    }

    fileprivate func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard isGuardEnabled, isRemoteAppActive else {
            return Unmanaged.passUnretained(event)
        }

        // Pass our own synthesized remote switch events straight through without re-intercepting
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        // In macOS 27 Input-Monitoring (.listenOnly) mode, enforce neutral ABC on every keystroke so
        // ONLY the remote server's language is ever used (zero Jamo split!) without modifying events.
        if !isDefaultTapActive {
            DispatchQueue.main.async {
                InputSourceController.shared.enforceNeutralWhileInRemote()
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let rawFlags = flags.rawValue

        if type == .flagsChanged {
            // Caps Lock (keyCode 57) trigger
            if keyCode == 57 && enabledLocalTriggers.contains(.capsLock) {
                InputSourceController.shared.enforceNeutralWhileInRemote()
                sendCleanRemoteLanguageSwitch(releaseHeldLeftCommand: false)
                return nil
            }

            // Right Command (54) or Right Option (61) solo-tap trigger
            if keyCode == 54 || keyCode == 61 {
                let isEnabledForKey = (keyCode == 54 && enabledLocalTriggers.contains(.rightCmdSolo)) ||
                                      (keyCode == 61 && enabledLocalTriggers.contains(.rightOptSolo))
                if isEnabledForKey {
                    let isDown = (keyCode == 54 && flags.contains(.maskCommand)) ||
                                 (keyCode == 61 && flags.contains(.maskAlternate))
                    if isDown {
                        pendingSoloModifierKeyCode = keyCode
                    } else if pendingSoloModifierKeyCode == keyCode {
                        pendingSoloModifierKeyCode = nil
                        InputSourceController.shared.enforceNeutralWhileInRemote()
                        sendCleanRemoteLanguageSwitch(releaseHeldLeftCommand: false)
                        return nil
                    }
                }
            } else {
                pendingSoloModifierKeyCode = nil
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            if keyCode == 49 && swallowNextSpaceUp {
                swallowNextSpaceUp = false
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            pendingSoloModifierKeyCode = nil

            // 1. Left Command + Space (⌘ + Space, checking left command bit so Right Cmd+Space remains free if desired)
            let isLeftCommandHeld = flags.contains(.maskCommand) &&
                ((rawFlags & Self.leftCommandDeviceMask) != 0 || (rawFlags & Self.rightCommandDeviceMask) == 0)
            let isLeftCmdSpace = (keyCode == 49 && isLeftCommandHeld && !flags.contains(.maskControl) && !flags.contains(.maskAlternate) && !flags.contains(.maskShift))

            if isLeftCmdSpace && enabledLocalTriggers.contains(.leftCmdSpace) {
                swallowNextSpaceUp = true
                InputSourceController.shared.enforceNeutralWhileInRemote()
                sendCleanRemoteLanguageSwitch(releaseHeldLeftCommand: true)
                return nil
            }

            // 2. Shift + Space trigger
            let isShiftSpace = (keyCode == 49 && flags.contains(.maskShift) && !flags.contains(.maskCommand) && !flags.contains(.maskControl) && !flags.contains(.maskAlternate))
            if isShiftSpace && enabledLocalTriggers.contains(.shiftSpace) {
                swallowNextSpaceUp = true
                InputSourceController.shared.enforceNeutralWhileInRemote()
                sendCleanRemoteLanguageSwitch(releaseHeldLeftCommand: false)
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    /// Dispatches a 100% clean, unambiguous input-source switch sequence directly to the frontmost remote desktop app
    /// so ONLY the remote server's language changes (Korean / English / Japanese), without ever leaking Command into it.
    private func sendCleanRemoteLanguageSwitch(releaseHeldLeftCommand: Bool) {
        let signal = remoteSignal
        DispatchQueue.main.async {
            func postTaggedKey(_ keyCode: CGKeyCode, down: Bool, flags: CGEventFlags) {
                guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { return }
                ev.flags = flags
                ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                ev.post(tap: .cghidEventTap)
            }

            // Release Left Command temporarily so Jump Desktop doesn't merge Command + Control + Space
            if releaseHeldLeftCommand {
                postTaggedKey(55, down: false, flags: [])
            }

            switch signal {
            case .ctrlOptSpace:
                postTaggedKey(59, down: true, flags: .maskControl)
                postTaggedKey(58, down: true, flags: [.maskControl, .maskAlternate])
                postTaggedKey(49, down: true, flags: [.maskControl, .maskAlternate])
                postTaggedKey(49, down: false, flags: [.maskControl, .maskAlternate])
                postTaggedKey(58, down: false, flags: .maskControl)
                postTaggedKey(59, down: false, flags: [])

            case .ctrlSpace:
                postTaggedKey(59, down: true, flags: .maskControl)
                postTaggedKey(49, down: true, flags: .maskControl)
                postTaggedKey(49, down: false, flags: .maskControl)
                postTaggedKey(59, down: false, flags: [])

            case .capsLock:
                postTaggedKey(57, down: true, flags: [])
                postTaggedKey(57, down: false, flags: [])

            case .f18Key:
                postTaggedKey(79, down: true, flags: [])
                postTaggedKey(79, down: false, flags: [])
            }

            InputSourceController.shared.enforceNeutralWhileInRemote()
        }
    }
}

private let toogetEventTapCallback: CGEventTapCallBack = { (proxy, type, event, refcon) in
    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<ToogetMenuBarController>.fromOpaque(refcon).takeUnretainedValue()
    return controller.handleEvent(proxy: proxy, type: type, event: event)
}
