import Foundation
import CoreGraphics
import Carbon
import AppKit

/// Cross-Platform Korean IME-Safe Input Engine for macOS.
/// Accepts universal key events from macOS, Windows (`VK_HANGUL` / Right Alt), or Ubuntu (`Hangul` / IBus / Fcitx)
/// and translates them into native macOS hardware `CGKeyCode` events.
public final class KoreanIMESafeInputEngine {
    public static let shared = KoreanIMESafeInputEngine()

    private var savedClientInputSourceID: String?

    private init() {}

    public func lockClientToEnglishABC() {
        guard let currentSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        if let idPtr = TISGetInputSourceProperty(currentSource, kTISPropertyInputSourceID) {
            let currentID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
            if !currentID.contains("ABC") && !currentID.contains("US") {
                savedClientInputSourceID = currentID
            }
        }
        selectInputSource(matchingAny: ["com.apple.keylayout.ABC", "com.apple.keylayout.US"])
    }

    public func restoreClientInputSource() {
        if let saved = savedClientInputSourceID {
            selectInputSource(matchingAny: [saved])
        }
    }

    @discardableResult
    public func toggleHostKoreanEnglishInputSource() -> String {
        let currentID = currentInputSourceID().lowercased()
        let isCurrentlyKorean = currentID.contains("korean") || currentID.contains("hangul")
        let isCurrentlyJapanese = currentID.contains("japanese") || currentID.contains("kotoeri") || currentID.contains("mozc") || currentID.contains("atok")

        // Check if Japanese input source is enabled on this Mac
        let hasJapanese = isInputSourceInstalled(matchingAny: [
            "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese",
            "com.apple.inputmethod.Kotoeri.Japanese",
            "com.apple.inputmethod.Kotoeri.KanaTyping.Japanese",
            "com.google.inputmethod.Japanese.base"
        ])

        if isCurrentlyKorean {
            if hasJapanese {
                // Cycle: Korean -> Japanese -> English (or direct toggle)
                _ = selectInputSource(matchingAny: [
                    "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese",
                    "com.apple.inputmethod.Kotoeri.Japanese",
                    "com.google.inputmethod.Japanese.base"
                ])
            } else {
                _ = selectInputSource(matchingAny: ["com.apple.keylayout.ABC", "com.apple.keylayout.US"])
            }
        } else if isCurrentlyJapanese {
            _ = selectInputSource(matchingAny: ["com.apple.keylayout.ABC", "com.apple.keylayout.US"])
        } else {
            let switched = selectInputSource(matchingAny: [
                "com.apple.inputmethod.Korean.2SetKorean",
                "com.apple.inputmethod.Korean",
                "com.apple.inputmethod.Korean.3SetKorean",
                "com.apple.inputmethod.Korean.390Sebulshik"
            ])
            if !switched && hasJapanese {
                _ = selectInputSource(matchingAny: [
                    "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese",
                    "com.apple.inputmethod.Kotoeri.Japanese",
                    "com.google.inputmethod.Japanese.base"
                ])
            } else if !switched {
                injectShortcutKey(virtualKey: 49, flags: .maskControl)
            }
        }
        return currentInputSourceDisplayName()
    }

    @discardableResult
    public func switchHostToKoreanInputSource() -> String {
        let switched = selectInputSource(matchingAny: [
            "com.apple.inputmethod.Korean.2SetKorean",
            "com.apple.inputmethod.Korean",
            "com.apple.inputmethod.Korean.3SetKorean",
            "com.apple.inputmethod.Korean.390Sebulshik"
        ])
        if !switched {
            injectShortcutKey(virtualKey: 49, flags: .maskControl)
        }
        return currentInputSourceDisplayName()
    }

    @discardableResult
    public func switchHostToEnglishInputSource() -> String {
        _ = selectInputSource(matchingAny: ["com.apple.keylayout.ABC", "com.apple.keylayout.US"])
        return currentInputSourceDisplayName()
    }

    @discardableResult
    public func switchHostToJapaneseInputSource() -> String {
        let switched = selectInputSource(matchingAny: [
            "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese",
            "com.apple.inputmethod.Kotoeri.Japanese",
            "com.apple.inputmethod.Kotoeri.KanaTyping.Japanese",
            "com.google.inputmethod.Japanese.base"
        ])
        if !switched {
            // Press macOS JIS Kana key (virtualKey 104) to activate Japanese input
            injectShortcutKey(virtualKey: 104, flags: [])
        }
        return currentInputSourceDisplayName()
    }

    public func currentInputSourceID() -> String {
        guard let currentSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPtr = TISGetInputSourceProperty(currentSource, kTISPropertyInputSourceID) else {
            return "com.apple.keylayout.ABC"
        }
        return Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
    }

    public func currentInputSourceDisplayName() -> String {
        let id = currentInputSourceID().lowercased()
        if id.contains("korean") || id.contains("hangul") {
            return "🇰🇷 한글 (2벌식)"
        } else if id.contains("japanese") || id.contains("kotoeri") || id.contains("mozc") || id.contains("atok") {
            return "🇯🇵 일본어 (로마자/한자 변환)"
        }
        return "🇺🇸 영문 (ABC)"
    }

    private func isInputSourceInstalled(matchingAny targetIDs: [String]) -> Bool {
        guard let cfList = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return false
        }
        for targetID in targetIDs {
            for source in cfList {
                if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                    let sourceID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                    if sourceID == targetID || sourceID.hasPrefix(targetID) {
                        return true
                    }
                }
            }
        }
        return false
    }

    @discardableResult
    private func selectInputSource(matchingAny targetIDs: [String]) -> Bool {
        guard let cfList = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return false
        }
        for targetID in targetIDs {
            for source in cfList {
                if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                    let sourceID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                    if sourceID == targetID || sourceID.hasPrefix(targetID) {
                        let status = TISSelectInputSource(source)
                        if status == noErr {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    /// Translates incoming key events from macOS, Windows, or Ubuntu clients into native macOS CGKeyCode events.
    public func injectKeyEvent(_ payload: KeyEventPayload) {
        if payload.universalCode == "KoreanMode" {
            if payload.isKeyDown {
                _ = switchHostToKoreanInputSource()
            }
            return
        }
        if payload.universalCode == "EnglishMode" || payload.universalCode == "Eisu" || payload.universalCode == "Lang2" {
            if payload.isKeyDown {
                _ = switchHostToEnglishInputSource()
            }
            return
        }
        if payload.universalCode == "JapaneseMode" || payload.universalCode == "KanaMode" {
            if payload.isKeyDown {
                _ = switchHostToJapaneseInputSource()
            }
            return
        }
        if payload.isIMEToggle || payload.universalCode == "HangulMode" {
            if payload.isKeyDown {
                _ = toggleHostKoreanEnglishInputSource()
            }
            return
        }

        let resolvedMacKeyCode = UniversalKeyMap.macKeyCode(for: payload.universalCode, fallback: payload.keyCode)

        guard let event = CGEvent(
            keyboardEventSource: nil,
            virtualKey: CGKeyCode(resolvedMacKeyCode),
            keyDown: payload.isKeyDown
        ) else {
            return
        }

        event.setIntegerValueField(.keyboardEventAutorepeat, value: payload.isAutoRepeat ? 1 : 0)

        var flags = CGEventFlags(rawValue: payload.rawFlags)
        // Reconstruct modifier flags when connecting from Windows or Ubuntu clients
        if payload.shiftKey { flags.insert(.maskShift) }
        if payload.ctrlKey { flags.insert(.maskControl) }
        if payload.altKey { flags.insert(.maskAlternate) }
        if payload.metaKey { flags.insert(.maskCommand) }
        flags.remove(.maskNonCoalesced)
        event.flags = flags

        event.post(tap: .cghidEventTap)
    }

    public func injectMouseEvent(_ payload: MouseEventPayload) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let clampedX = max(0.0, min(1.0, payload.normalizedX))
        let clampedY = max(0.0, min(1.0, payload.normalizedY))

        let screenPoint = CGPoint(
            x: bounds.origin.x + clampedX * bounds.width,
            y: bounds.origin.y + clampedY * bounds.height
        )

        let (eventType, mouseButton): (CGEventType, CGMouseButton) = {
            switch payload.action {
            case .move: return (.mouseMoved, .left)
            case .leftDown: return (.leftMouseDown, .left)
            case .leftUp: return (.leftMouseUp, .left)
            case .leftDrag: return (.leftMouseDragged, .left)
            case .rightDown: return (.rightMouseDown, .right)
            case .rightUp: return (.rightMouseUp, .right)
            case .rightDrag: return (.rightMouseDragged, .right)
            case .otherDown: return (.otherMouseDown, .center)
            case .otherUp: return (.otherMouseUp, .center)
            case .otherDrag: return (.otherMouseDragged, .center)
            }
        }()

        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: eventType,
            mouseCursorPosition: screenPoint,
            mouseButton: mouseButton
        ) else {
            return
        }

        event.setIntegerValueField(.mouseEventClickState, value: max(1, payload.clickCount))
        if payload.rawFlags != 0 {
            event.flags = CGEventFlags(rawValue: payload.rawFlags)
        }
        event.post(tap: .cghidEventTap)
    }

    public func injectScrollEvent(_ payload: ScrollEventPayload) {
        let units: CGScrollEventUnit = payload.isContinuous ? .pixel : .line
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: units,
            wheelCount: 2,
            wheel1: Int32(payload.deltaY),
            wheel2: Int32(payload.deltaX),
            wheel3: 0
        ) else {
            return
        }
        event.post(tap: .cghidEventTap)
    }

    private func injectShortcutKey(virtualKey: CGKeyCode, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
}
