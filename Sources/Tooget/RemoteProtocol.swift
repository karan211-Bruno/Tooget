import Foundation
import CoreGraphics

/// Universal Cross-Platform Remote Protocol (macOS <-> Windows <-> Ubuntu Linux).
///
/// Works seamlessly across all 9 OS combinations:
/// - macOS <-> Windows, macOS <-> Ubuntu, macOS <-> macOS
/// - Windows <-> Windows, Windows <-> Ubuntu, Ubuntu <-> Ubuntu
///
/// KEY DESIGN FOR ZERO KOREAN JAMO SEPARATION ("ㅎㅏㄴㄱㅡㄹ" 방지):
/// Instead of sending OS-specific virtual key codes or IME-composed Unicode characters,
/// every client sends the universal physical key identifier (`universalCode`, matching W3C `KeyboardEvent.code`,
/// e.g. `"KeyG"` for physical G / Korean 'ㅎ', `"KeyK"` for physical K / Korean 'ㅏ') alongside native `keyCode`.
/// The receiving Host translates `universalCode` directly into its native hardware scancode:
/// - macOS Host: `CGKeyCode` via `CGEvent(keyboardEventSource: nil, virtualKey:keyDown:)`
/// - Windows Host: Win32 Hardware ScanCode + `VK_HANGUL` (`0x15`) via `SendInput` (`KEYEVENTF_SCANCODE`)
/// - Ubuntu Host: Linux evdev / X11 `KeySym` + `Hangul` (`0xff31`) via `XTestFakeKeyEvent` / `uinput` / `ibus`
public enum PacketType: UInt8 {
    case handshake = 1
    case resolutionRequest = 2
    case keyEvent = 3
    case mouseEvent = 4
    case scrollEvent = 5
    case videoConfig = 6      // H.264 SPS/PPS parameter sets
    case videoFrame = 7       // H.264 AVCC frame
    case imeSyncRequest = 8   // Universal Korean/English toggle request
    case statusUpdate = 9
    case ping = 10
    case jpegFrame = 11       // Universal cross-platform low-latency JPEG/WebP frame (for Windows/Ubuntu/Web interoperability)
}

public struct KeyEventPayload: Codable {
    /// macOS CGKeyCode, Windows VK, or Linux keycode (optional when `universalCode` is provided)
    public let keyCode: UInt16
    /// Universal W3C physical key code (e.g. "KeyA", "KeyG", "Space", "HangulMode", "CapsLock")
    public let universalCode: String
    public let isKeyDown: Bool
    public let isAutoRepeat: Bool
    public let rawFlags: UInt64
    /// Explicit cross-platform modifier flags so Windows/Ubuntu/macOS interpret Shift/Ctrl/Alt/Meta identically
    public let shiftKey: Bool
    public let ctrlKey: Bool
    public let altKey: Bool
    public let metaKey: Bool
    /// True when the user pressed Korean/English toggle (CapsLock, Right Alt/Han/Eng, Right Cmd, Shift+Space, or Ctrl+Space)
    public let isIMEToggle: Bool

    public init(
        keyCode: UInt16,
        universalCode: String = "",
        isKeyDown: Bool,
        isAutoRepeat: Bool,
        rawFlags: UInt64,
        shiftKey: Bool = false,
        ctrlKey: Bool = false,
        altKey: Bool = false,
        metaKey: Bool = false,
        isIMEToggle: Bool = false
    ) {
        self.keyCode = keyCode
        self.universalCode = universalCode.isEmpty ? UniversalKeyMap.macKeyCodeToUniversal(keyCode) : universalCode
        self.isKeyDown = isKeyDown
        self.isAutoRepeat = isAutoRepeat
        self.rawFlags = rawFlags
        self.shiftKey = shiftKey
        self.ctrlKey = ctrlKey
        self.altKey = altKey
        self.metaKey = metaKey
        self.isIMEToggle = isIMEToggle
    }
}

/// Maps between Universal W3C `KeyboardEvent.code` strings and macOS hardware `CGKeyCode`.
/// Ensures a Windows PC or Ubuntu machine typing Korean 2-Set onto a Mac mini (or vice versa)
/// hits the exact physical key position without ever triggering Jamo separation.
public enum UniversalKeyMap {
    public static let universalToMac: [String: UInt16] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7,
        "KeyC": 8, "KeyV": 9, "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15,
        "KeyY": 16, "KeyT": 17, "Digit1": 18, "Digit2": 19, "Digit3": 20, "Digit4": 21,
        "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27,
        "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33,
        "KeyI": 34, "KeyP": 35, "Enter": 36, "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40,
        "Semicolon": 41, "Backslash": 42, "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46,
        "Period": 47, "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51, "Escape": 53,
        "MetaRight": 54, "MetaLeft": 55, "ShiftLeft": 56, "CapsLock": 57, "AltLeft": 58,
        "ControlLeft": 59, "ShiftRight": 60, "AltRight": 61, "ControlRight": 62,
        "F17": 64, "NumpadDecimal": 65, "NumpadMultiply": 67, "NumpadAdd": 69, "NumLock": 71,
        "NumpadDivide": 75, "NumpadEnter": 76, "NumpadSubtract": 78, "F18": 79, "F19": 80,
        "NumpadEqual": 81, "Numpad0": 82, "Numpad1": 83, "Numpad2": 84, "Numpad3": 85,
        "Numpad4": 86, "Numpad5": 87, "Numpad6": 88, "Numpad7": 89, "F20": 90,
        "Numpad8": 91, "Numpad9": 92, "F5": 96, "F6": 97, "F7": 98, "F3": 99, "F8": 100,
        "F9": 101, "F11": 103, "F13": 105, "F16": 106, "F14": 107, "F10": 109, "F12": 111,
        "F15": 113, "Help": 114, "Home": 115, "PageUp": 116, "Delete": 117, "F4": 118,
        "End": 119, "F2": 120, "PageDown": 121, "F1": 122, "ArrowLeft": 123, "ArrowRight": 124,
        "ArrowDown": 125, "ArrowUp": 126,
        // Korean & Japanese (JIS / IME) dedicated physical keys
        "HangulMode": 104, "Lang1": 104, "KanaMode": 104, // macOS Kana (かな) / Korean Han/Eng
        "HanjaMode": 102, "Lang2": 102, "Eisu": 102,      // macOS Eisu (英数)
        "IntlYen": 93, "IntlRo": 94, "Convert": 104, "NonConvert": 102,
        "JapaneseMode": 104
    ]

    public static let macToUniversal: [UInt16: String] = {
        var rev: [UInt16: String] = [:]
        for (k, v) in universalToMac where rev[v] == nil {
            rev[v] = k
        }
        return rev
    }()

    public static func macKeyCode(for universalCode: String, fallback: UInt16) -> UInt16 {
        return universalToMac[universalCode] ?? fallback
    }

    public static func macKeyCodeToUniversal(_ keyCode: UInt16) -> String {
        return macToUniversal[keyCode] ?? "KeyUnknown_\(keyCode)"
    }
}

public enum MouseActionType: UInt8, Codable {
    case move = 0
    case leftDown = 1
    case leftUp = 2
    case leftDrag = 3
    case rightDown = 4
    case rightUp = 5
    case rightDrag = 6
    case otherDown = 7
    case otherUp = 8
    case otherDrag = 9
}

public struct MouseEventPayload: Codable {
    public let action: MouseActionType
    public let normalizedX: Double
    public let normalizedY: Double
    public let clickCount: Int64
    public let rawFlags: UInt64

    public init(action: MouseActionType, normalizedX: Double, normalizedY: Double, clickCount: Int64, rawFlags: UInt64) {
        self.action = action
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.clickCount = clickCount
        self.rawFlags = rawFlags
    }
}

public struct ScrollEventPayload: Codable {
    public let deltaX: Double
    public let deltaY: Double
    public let isContinuous: Bool
    public let normalizedX: Double
    public let normalizedY: Double

    public init(deltaX: Double, deltaY: Double, isContinuous: Bool, normalizedX: Double, normalizedY: Double) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.isContinuous = isContinuous
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
    }
}

public struct ResolutionRequestPayload: Codable {
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let scaleFactor: Double
    public let refreshRate: Int
    public let matchHostPhysicalResolution: Bool
    public let clientPlatform: String

    public init(
        logicalWidth: Int,
        logicalHeight: Int,
        scaleFactor: Double,
        refreshRate: Int = 60,
        matchHostPhysicalResolution: Bool = true,
        clientPlatform: String = "macOS"
    ) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.scaleFactor = scaleFactor
        self.refreshRate = refreshRate
        self.matchHostPhysicalResolution = matchHostPhysicalResolution
        self.clientPlatform = clientPlatform
    }
}

public struct StatusUpdatePayload: Codable {
    public let hostPlatform: String
    public let hostResolution: String
    public let hostInputSource: String
    public let message: String

    public init(hostPlatform: String = "macOS", hostResolution: String, hostInputSource: String, message: String) {
        self.hostPlatform = hostPlatform
        self.hostResolution = hostResolution
        self.hostInputSource = hostInputSource
        self.message = message
    }
}

public enum PacketFramer {
    public static func encode(type: PacketType, payload: Data) -> Data {
        var data = Data(capacity: 5 + payload.count)
        data.append(type.rawValue)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    public static func encodeJSON<T: Encodable>(type: PacketType, value: T) throws -> Data {
        let json = try JSONEncoder().encode(value)
        return encode(type: type, payload: json)
    }
}
