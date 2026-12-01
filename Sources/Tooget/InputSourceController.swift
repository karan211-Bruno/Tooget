import Carbon
import Foundation

/// Ultra-reliable Carbon Text Input Source (TIS) controller.
/// Enforces "Server-Language-Only" mode by keeping the local Mac client in neutral English (ABC)
/// while a remote desktop screen is focused, regardless of whether the client was previously in
/// Korean, English, or Japanese — and cleanly restores the client's original language upon leaving.
public final class InputSourceController {
    public static let shared = InputSourceController()

    private var savedLocalInputSourceID: String?
    private var isLockedToNeutral: Bool = false

    private init() {}

    /// Returns the bundle/source ID of the currently active macOS input source.
    public func currentInputSourceID() -> String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return "com.apple.keylayout.ABC"
        }
        return Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
    }

    /// Returns true if the given input source ID is a neutral ASCII layout (ABC / US)
    /// that sends pure physical hardware keycodes without local IME pre-composition.
    public func isNeutralASCIILayout(_ sourceID: String) -> Bool {
        let lower = sourceID.lowercased()
        if lower.contains("korean") || lower.contains("hangul") ||
           lower.contains("japanese") || lower.contains("kotoeri") ||
           lower.contains("mozc") || lower.contains("chinese") ||
           lower.contains("pinyin") || lower.contains("zhuyin") {
            return false
        }
        return lower.contains(".abc") || lower.contains(".us") || lower.hasPrefix("com.apple.keylayout.")
    }

    /// Saves the user's current local language (Korean / English / Japanese) and locks the local client
    /// to neutral English (ABC) so the remote server's own language state is followed 100%.
    public func enterRemoteSession() {
        let current = currentInputSourceID()
        if !isLockedToNeutral {
            savedLocalInputSourceID = current
            isLockedToNeutral = true
        }
        if !isNeutralASCIILayout(current) {
            selectNeutralABC()
        }
    }

    /// Ensures the local client stays in neutral English (ABC) if something attempted to switch it locally
    /// while the user is still inside the remote desktop window.
    public func enforceNeutralWhileInRemote() {
        guard isLockedToNeutral else { return }
        let current = currentInputSourceID()
        if !isNeutralASCIILayout(current) {
            selectNeutralABC()
        }
    }

    /// Restores the exact local language (Korean / English / Japanese) the user was using on their Mac
    /// before clicking into the remote desktop window.
    public func leaveRemoteSession() {
        guard isLockedToNeutral else { return }
        isLockedToNeutral = false
        if let saved = savedLocalInputSourceID, !saved.isEmpty {
            _ = selectInputSource(matchingAny: [saved])
        }
    }

    @discardableResult
    public func selectNeutralABC() -> Bool {
        if selectInputSource(matchingAny: [
            "com.apple.keylayout.ABC",
            "com.apple.keylayout.US",
            "com.apple.keylayout.USInternational-PC"
        ]) {
            return true
        }
        // Fallback: pick any enabled ASCII-capable keyboard layout
        let filter = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
            kTISPropertyInputSourceIsASCIICapable: kCFBooleanTrue!,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue!
        ] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return false
        }
        for source in list {
            if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                let sid = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                if isNeutralASCIILayout(sid) && TISSelectInputSource(source) == noErr {
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    private func selectInputSource(matchingAny targetIDs: [String]) -> Bool {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return false
        }
        for targetID in targetIDs {
            for source in list {
                if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
                    let sourceID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                    if sourceID == targetID {
                        if TISSelectInputSource(source) == noErr {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }
}
