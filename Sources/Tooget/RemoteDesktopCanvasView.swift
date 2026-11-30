import AppKit
import CoreVideo
import QuartzCore
import Network

/// Custom NSView that renders both hardware-decoded `CVPixelBuffer` (H.264) and universal cross-platform JPEG frames
/// (from Windows / Ubuntu hosts) via `CALayer`, while intercepting 100% of raw keyboard and mouse events
/// BEFORE the local OS IME can touch them.
public final class RemoteDesktopCanvasView: NSView {
    public var onKeyEvent: ((KeyEventPayload) -> Void)?
    public var onMouseEvent: ((MouseEventPayload) -> Void)?
    public var onScrollEvent: ((ScrollEventPayload) -> Void)?
    public var onResolutionChanged: ((Int, Int, Double) -> Void)?

    private let videoLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var resizeDebounceWorkItem: DispatchWorkItem?
    private var lastSentSize: CGSize = .zero

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayer()
    }

    private func setupLayer() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1.0).cgColor

        videoLayer.contentsGravity = .resizeAspect
        videoLayer.magnificationFilter = .trilinear
        videoLayer.minificationFilter = .trilinear
        layer?.addSublayer(videoLayer)
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()

        scheduleResolutionSyncIfNeeded()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    /// Renders a hardware-decoded H.264 CVPixelBuffer directly via IOSurface on the GPU.
    public func displayPixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.videoLayer.contents = ioSurface ?? pixelBuffer
            CATransaction.commit()
        }
    }

    /// Renders a cross-platform JPEG/WebP frame received from a Windows, Ubuntu, or macOS host.
    public func displayEncodedImageFrame(_ data: Data) {
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                  jpegDataProviderSource: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) ?? NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.videoLayer.contents = cgImage
            CATransaction.commit()
        }
    }

    // MARK: - First Responder & Local IME Bypass

    public override var acceptsFirstResponder: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
        return true
    }

    public override func resignFirstResponder() -> Bool {
        KoreanIMESafeInputEngine.shared.restoreClientInputSource()
        return true
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return false }
        if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 12 {
            return false
        }
        handleRawKey(event: event, isDown: true)
        return true
    }

    public override func keyDown(with event: NSEvent) {
        handleRawKey(event: event, isDown: true)
    }

    public override func keyUp(with event: NSEvent) {
        handleRawKey(event: event, isDown: false)
    }

    public override func flagsChanged(with event: NSEvent) {
        let keyCode = event.keyCode
        let rawFlags = UInt64(event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue))
        let universal = UniversalKeyMap.macKeyCodeToUniversal(keyCode)

        // Caps Lock (57) toggles Korean/English on the remote host (whether macOS, Windows, or Ubuntu)
        if keyCode == 57 {
            KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()
            onKeyEvent?(KeyEventPayload(
                keyCode: keyCode,
                universalCode: "HangulMode",
                isKeyDown: true,
                isAutoRepeat: false,
                rawFlags: rawFlags,
                isIMEToggle: true
            ))
            return
        }

        let flagForKey: NSEvent.ModifierFlags = {
            switch keyCode {
            case 56, 60: return .shift
            case 59, 62: return .control
            case 58, 61: return .option
            case 55, 54: return .command
            default: return []
            }
        }()

        let isDown = !flagForKey.isEmpty && event.modifierFlags.contains(flagForKey)

        onKeyEvent?(KeyEventPayload(
            keyCode: keyCode,
            universalCode: universal,
            isKeyDown: isDown,
            isAutoRepeat: false,
            rawFlags: rawFlags,
            shiftKey: event.modifierFlags.contains(.shift),
            ctrlKey: event.modifierFlags.contains(.control),
            altKey: event.modifierFlags.contains(.option),
            metaKey: event.modifierFlags.contains(.command),
            isIMEToggle: false
        ))
    }

    private func handleRawKey(event: NSEvent, isDown: Bool) {
        KoreanIMESafeInputEngine.shared.lockClientToEnglishABC()

        let keyCode = event.keyCode
        let rawFlags = UInt64(event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue))
        let universal = UniversalKeyMap.macKeyCodeToUniversal(keyCode)

        // Support Ctrl+Space, Shift+Space (Windows/Ubuntu convention), or F18 (Karabiner convention) as Korean/English toggle
        let isCtrlSpace = (keyCode == 49 && event.modifierFlags.contains(.control))
        let isShiftSpace = (keyCode == 49 && event.modifierFlags.contains(.shift))
        let isF18Toggle = (keyCode == 79 || keyCode == 104)

        if isCtrlSpace || isShiftSpace || isF18Toggle {
            onKeyEvent?(KeyEventPayload(
                keyCode: keyCode,
                universalCode: "HangulMode",
                isKeyDown: isDown,
                isAutoRepeat: event.isARepeat,
                rawFlags: rawFlags,
                isIMEToggle: true
            ))
            return
        }

        onKeyEvent?(KeyEventPayload(
            keyCode: keyCode,
            universalCode: universal,
            isKeyDown: isDown,
            isAutoRepeat: event.isARepeat,
            rawFlags: rawFlags,
            shiftKey: event.modifierFlags.contains(.shift),
            ctrlKey: event.modifierFlags.contains(.control),
            altKey: event.modifierFlags.contains(.option),
            metaKey: event.modifierFlags.contains(.command),
            isIMEToggle: false
        ))
    }

    // MARK: - Mouse & Trackpad Events

    public override func mouseMoved(with event: NSEvent) {
        sendMouse(event: event, action: .move)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendMouse(event: event, action: .leftDown)
    }

    public override func mouseUp(with event: NSEvent) {
        sendMouse(event: event, action: .leftUp)
    }

    public override func mouseDragged(with event: NSEvent) {
        sendMouse(event: event, action: .leftDrag)
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendMouse(event: event, action: .rightMouseDownAction)
    }

    public override func rightMouseUp(with event: NSEvent) {
        sendMouse(event: event, action: .rightUp)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        sendMouse(event: event, action: .rightDrag)
    }

    public override func otherMouseDown(with event: NSEvent) {
        sendMouse(event: event, action: .otherDown)
    }

    public override func otherMouseUp(with event: NSEvent) {
        sendMouse(event: event, action: .otherUp)
    }

    public override func otherMouseDragged(with event: NSEvent) {
        sendMouse(event: event, action: .otherDrag)
    }

    public override func scrollWheel(with event: NSEvent) {
        let norm = normalizedPoint(for: event)
        let payload = ScrollEventPayload(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: Double(event.scrollingDeltaY),
            isContinuous: event.hasPreciseScrollingDeltas,
            normalizedX: norm.x,
            normalizedY: norm.y
        )
        onScrollEvent?(payload)
    }

    private func sendMouse(event: NSEvent, action: MouseActionType) {
        let norm = normalizedPoint(for: event)
        let rawFlags = UInt64(event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue))
        let payload = MouseEventPayload(
            action: action,
            normalizedX: norm.x,
            normalizedY: norm.y,
            clickCount: Int64(max(1, event.clickCount)),
            rawFlags: rawFlags
        )
        onMouseEvent?(payload)
    }

    private func normalizedPoint(for event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        let w = max(1.0, bounds.width)
        let h = max(1.0, bounds.height)
        let normX = max(0.0, min(1.0, local.x / w))
        let normY = max(0.0, min(1.0, 1.0 - (local.y / h)))
        return CGPoint(x: normX, y: normY)
    }

    public func triggerImmediateResolutionSync() {
        let size = bounds.size
        guard size.width >= 320, size.height >= 240 else { return }
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        lastSentSize = size
        onResolutionChanged?(Int(size.width), Int(size.height), scale)
    }

    private func scheduleResolutionSyncIfNeeded() {
        let size = bounds.size
        guard size.width >= 320, size.height >= 240 else { return }
        guard abs(size.width - lastSentSize.width) > 8 || abs(size.height - lastSentSize.height) > 8 else { return }

        resizeDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.triggerImmediateResolutionSync()
        }
        resizeDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
}

private extension MouseActionType {
    static var rightMouseDownAction: MouseActionType { .rightDown }
}
