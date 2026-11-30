import AppKit
import Carbon
import CoreGraphics
import Foundation

/// Directly fixes Korean Hangul Jamo separation ("ㅎㅏㄴㄱㅡㄹ") & Japanese IME conflicts inside `Jump Desktop.app`!
public final class JumpDesktopCompanion {
    public static let shared = JumpDesktopCompanion()

    public var isEnabled: Bool = true {
        didSet {
            onStatusChanged?(statusSummary)
        }
    }
    public var onStatusChanged: ((String) -> Void)?

    private let jumpBundleID = "com.p5sys.jump.mac.viewer"
    private var isJumpDesktopFrontmost: Bool = false
    private var guardTimer: Timer?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var statusItem: NSStatusItem?
    private var pendingRightCmdOrOptKeyCode: Int64?

    private init() {}

    public var statusSummary: String {
        if !isEnabled {
            return "일시 중지됨"
        }
        if isJumpDesktopFrontmost {
            return "🟢 Jump Desktop 자모분리 방지 작동 중 (로컬 맥북 ABC 고정 • 왼쪽 ⌘+Space 한/영/일 전환)"
        }
        let jumpRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: jumpBundleID).isEmpty
        if jumpRunning {
            return "🟢 Jump Desktop 실행 감지됨 — Jump Desktop 창 클릭 시 자모분리 방지가 자동 작동합니다"
        }
        return "🟢 Jump Desktop 자모분리 방지 가드 대기 중"
    }

    public func start() {
        setupMenuBarStatusItem()
        setupWorkspaceNotifications()
        setupEventTap()
        startGuardTimer()
        checkFrontmostApp()
        // Immediately lock local MacBook to English (ABC) if Jump Desktop is already running!
        if !NSRunningApplication.runningApplications(withBundleIdentifier: jumpBundleID).isEmpty {
            KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
        }
    }

    private func setupMenuBarStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = "🇰🇷Tooget"
            button.toolTip = "Tooget — Jump Desktop 한글/일본어 자모분리 0% 가드 활성 중"
        }

        let menu = NSMenu()
        let titleItem = NSMenuItem(title: "✨ Tooget: Jump Desktop 자모분리 방지 켜짐", action: nil, keyEquivalent: "")
        menu.addItem(titleItem)
        menu.addItem(NSMenuItem.separator())

        let sendHanEngItem = NSMenuItem(title: "🇰🇷/🇺🇸/🇯🇵 원격 맥미니 한·영·일 전환 (왼쪽 ⌘+Space)", action: #selector(triggerRemoteLanguageSwitchFromMenu), keyEquivalent: "")
        sendHanEngItem.target = self
        menu.addItem(sendHanEngItem)

        let forceABCItem = NSMenuItem(title: "🔒 지금 로컬 맥북 영문(ABC) 강제 고정", action: #selector(forceLocalABCNow), keyEquivalent: "")
        forceABCItem.target = self
        menu.addItem(forceABCItem)

        menu.addItem(NSMenuItem.separator())
        let showWindowItem = NSMenuItem(title: "🖥 Tooget 메인 창 열기", action: #selector(bringToogetWindowToFront), keyEquivalent: "")
        showWindowItem.target = self
        menu.addItem(showWindowItem)

        let quitItem = NSMenuItem(title: "Tooget 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    @objc private func triggerRemoteLanguageSwitchFromMenu() {
        if let jumpApp = NSRunningApplication.runningApplications(withBundleIdentifier: jumpBundleID).first {
            jumpApp.activate(options: [.activateIgnoringOtherApps])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
                self.postRemoteLanguageSwitchToJumpDesktop()
            }
        }
    }

    @objc private func forceLocalABCNow() {
        KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
    }

    @objc private func bringToogetWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }

    private func setupWorkspaceNotifications() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkFrontmostApp()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isEnabled, self.isJumpDesktopFrontmost else { return }
            let currentID = KoreanIMESafeInputEngine.shared.currentInputSourceID()
            if !currentID.contains("ABC") && !currentID.contains("US") {
                KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
            }
        }
    }

    private func startGuardTimer() {
        guardTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self = self, self.isEnabled else { return }
            self.checkFrontmostApp()
            if self.isJumpDesktopFrontmost {
                let currentID = KoreanIMESafeInputEngine.shared.currentInputSourceID()
                if !currentID.contains("ABC") && !currentID.contains("US") {
                    KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
                }
            }
        }
    }

    private func checkFrontmostApp() {
        guard isEnabled else { return }
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let nowJump = (frontBundle == jumpBundleID)

        if nowJump && !isJumpDesktopFrontmost {
            isJumpDesktopFrontmost = true
            KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
            statusItem?.button?.title = "🇰🇷Tooget(작동중)"
            onStatusChanged?(statusSummary)
        } else if !nowJump && isJumpDesktopFrontmost {
            isJumpDesktopFrontmost = false
            statusItem?.button?.title = "🇰🇷Tooget"
            onStatusChanged?(statusSummary)
        }
    }

    private func setupEventTap() {
        let mask = (1 << CGEventType.keyDown.rawValue) |
                   (1 << CGEventType.keyUp.rawValue) |
                   (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: jumpDesktopEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }

    fileprivate func handleTappedEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard isEnabled, isJumpDesktopFrontmost else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == 0x7006E7 {
            return Unmanaged.passUnretained(event)
        }

        // Keep local MacBook in English (ABC) at all times while typing in Jump Desktop
        KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        if type == .flagsChanged {
            // Caps Lock (57) inside Jump Desktop -> toggle remote Mac mini language!
            if keyCode == 57 {
                KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
                postRemoteLanguageSwitchToJumpDesktop()
                return nil
            }

            if keyCode == 54 || keyCode == 61 {
                let isDown = (keyCode == 54 && flags.contains(.maskCommand)) ||
                             (keyCode == 61 && flags.contains(.maskAlternate))
                if isDown {
                    pendingRightCmdOrOptKeyCode = keyCode
                } else if pendingRightCmdOrOptKeyCode == keyCode {
                    pendingRightCmdOrOptKeyCode = nil
                    KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
                    postRemoteLanguageSwitchToJumpDesktop()
                    return nil
                }
            } else {
                pendingRightCmdOrOptKeyCode = nil
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown || type == .keyUp {
            pendingRightCmdOrOptKeyCode = nil

            // In-place transform: When user presses Left Command + Space (⌘ + Space) or Shift + Space inside Jump Desktop,
            // transform its modifier flag in-place to Control + Space (⌃ + Space), which Jump Desktop passes straight to
            // the remote Mac mini's Input Source Switcher without triggering local MacBook Spotlight or local IME!
            let isCmdSpace = (keyCode == 49 && flags.contains(.maskCommand))
            let isShiftSpace = (keyCode == 49 && flags.contains(.maskShift))

            if isCmdSpace || isShiftSpace {
                KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
                event.flags = .maskControl
                return Unmanaged.passUnretained(event)
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func postRemoteLanguageSwitchToJumpDesktop() {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false) {
            down.flags = .maskControl
            up.flags = .maskControl
            down.setIntegerValueField(.eventSourceUserData, value: 0x7006E7)
            up.setIntegerValueField(.eventSourceUserData, value: 0x7006E7)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
}

private let jumpDesktopEventTapCallback: CGEventTapCallBack = { (proxy, type, event, refcon) in
    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
    let companion = Unmanaged<JumpDesktopCompanion>.fromOpaque(refcon).takeUnretainedValue()
    return companion.handleTappedEvent(proxy: proxy, type: type, event: event)
}
