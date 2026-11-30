import Foundation
import CoreGraphics
import AppKit

/// Manages dynamic resolution & Retina HiDPI matching on the Host (Mac mini).
/// Mimics Jump Desktop's "Match Client Resolution" feature:
/// 1. Finds the closest native or HiDPI (2x Retina) `CGDisplayMode` matching the MacBook's window/screen aspect ratio & resolution.
/// 2. Switches the Mac mini display mode dynamically via `CGConfigureDisplayWithDisplayMode` when requested.
/// 3. Restores the original Mac mini display mode cleanly on disconnect.
/// 4. Also returns target pixel dimensions for `ScreenCaptureKit` (`SCStreamConfiguration`) so the video stream matches 1:1.
public final class DisplayResolutionManager {
    public static let shared = DisplayResolutionManager()

    private var originalDisplayMode: CGDisplayMode?
    private let mainDisplayID = CGMainDisplayID()

    private init() {
        self.originalDisplayMode = CGDisplayCopyDisplayMode(mainDisplayID)
    }

    public struct DisplayMatchResult {
        public let appliedPhysicalChange: Bool
        public let activeLogicalWidth: Int
        public let activeLogicalHeight: Int
        public let activePixelWidth: Int
        public let activePixelHeight: Int
        public let description: String
    }

    /// Queries all display modes (including hidden HiDPI / low-res modes) and switches the Mac mini display
    /// to match the client MacBook's requested logical width, height, and Retina scale factor.
    public func matchClientResolution(_ request: ResolutionRequestPayload) -> DisplayMatchResult {
        let targetLogicalW = max(800, request.logicalWidth)
        let targetLogicalH = max(600, request.logicalHeight)
        let targetScale = max(1.0, min(2.0, request.scaleFactor))
        let targetPixelW = Int(Double(targetLogicalW) * targetScale)
        let targetPixelH = Int(Double(targetLogicalH) * targetScale)

        guard request.matchHostPhysicalResolution else {
            return DisplayMatchResult(
                appliedPhysicalChange: false,
                activeLogicalWidth: targetLogicalW,
                activeLogicalHeight: targetLogicalH,
                activePixelWidth: targetPixelW,
                activePixelHeight: targetPixelH,
                description: "Stream-scaled to \(targetLogicalW)x\(targetLogicalH) @\(Int(targetScale))x (\(targetPixelW)x\(targetPixelH)px)"
            )
        }

        let options: CFDictionary = [
            kCGDisplayShowDuplicateLowResolutionModes as String: kCFBooleanTrue!
        ] as CFDictionary

        guard let modeList = CGDisplayCopyAllDisplayModes(mainDisplayID, options) as? [CGDisplayMode],
              !modeList.isEmpty else {
            return currentDisplayFallback(targetPixelW: targetPixelW, targetPixelH: targetPixelH)
        }

        let targetAspect = Double(targetLogicalW) / Double(targetLogicalH)

        // Score each usable display mode by how closely it matches:
        // 1. HiDPI status (prefer HiDPI when client scale >= 1.5)
        // 2. Logical resolution (width x height)
        // 3. Aspect ratio (e.g. 16:10 MacBook Air/Pro vs 16:9)
        let wantsHiDPI = targetScale >= 1.5

        var bestMode: CGDisplayMode?
        var bestScore = Double.greatestFiniteMagnitude

        for mode in modeList where mode.isUsableForDesktopGUI() {
            let modeLogicalW = mode.width
            let modeLogicalH = mode.height
            let modePixelW = mode.pixelWidth
            guard modeLogicalW >= 800, modeLogicalH >= 600 else { continue }

            let isHiDPI = (modePixelW >= modeLogicalW * 2)
            let modeAspect = Double(modeLogicalW) / Double(modeLogicalH)

            let aspectDiff = abs(modeAspect - targetAspect)
            let widthDiff = abs(Double(modeLogicalW - targetLogicalW)) / Double(targetLogicalW)
            let heightDiff = abs(Double(modeLogicalH - targetLogicalH)) / Double(targetLogicalH)
            let hiDPIPenalty = (wantsHiDPI == isHiDPI) ? 0.0 : 0.35

            let score = (aspectDiff * 4.0) + widthDiff + heightDiff + hiDPIPenalty
            if score < bestScore {
                bestScore = score
                bestMode = mode
            }
        }

        if let chosenMode = bestMode {
            var configRef: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef {
                let err = CGConfigureDisplayWithDisplayMode(config, mainDisplayID, chosenMode, nil)
                if err == .success && CGCompleteDisplayConfiguration(config, .forSession) == .success {
                    let scale = chosenMode.pixelWidth / max(1, chosenMode.width)
                    return DisplayMatchResult(
                        appliedPhysicalChange: true,
                        activeLogicalWidth: chosenMode.width,
                        activeLogicalHeight: chosenMode.height,
                        activePixelWidth: chosenMode.pixelWidth,
                        activePixelHeight: chosenMode.pixelHeight,
                        description: "Matched Host Display: \(chosenMode.width)x\(chosenMode.height) @\(scale)x (\(chosenMode.pixelWidth)x\(chosenMode.pixelHeight)px)"
                    )
                } else {
                    CGCancelDisplayConfiguration(config)
                }
            }
        }

        return currentDisplayFallback(targetPixelW: targetPixelW, targetPixelH: targetPixelH)
    }

    /// Restores the Mac mini's original display resolution when the remote session ends.
    public func restoreOriginalResolution() {
        guard let original = originalDisplayMode else { return }
        var configRef: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef {
            if CGConfigureDisplayWithDisplayMode(config, mainDisplayID, original, nil) == .success {
                CGCompleteDisplayConfiguration(config, .forSession)
            } else {
                CGCancelDisplayConfiguration(config)
            }
        }
    }

    public func currentResolutionSummary() -> String {
        if let mode = CGDisplayCopyDisplayMode(mainDisplayID) {
            let scale = mode.pixelWidth / max(1, mode.width)
            return "\(mode.width)x\(mode.height) @\(scale)x"
        }
        let bounds = CGDisplayBounds(mainDisplayID)
        return "\(Int(bounds.width))x\(Int(bounds.height))"
    }

    private func currentDisplayFallback(targetPixelW: Int, targetPixelH: Int) -> DisplayMatchResult {
        if let current = CGDisplayCopyDisplayMode(mainDisplayID) {
            return DisplayMatchResult(
                appliedPhysicalChange: false,
                activeLogicalWidth: current.width,
                activeLogicalHeight: current.height,
                activePixelWidth: targetPixelW,
                activePixelHeight: targetPixelH,
                description: "Host native \(current.width)x\(current.height), stream scaled to \(targetPixelW)x\(targetPixelH)px"
            )
        }
        return DisplayMatchResult(
            appliedPhysicalChange: false,
            activeLogicalWidth: targetPixelW / 2,
            activeLogicalHeight: targetPixelH / 2,
            activePixelWidth: targetPixelW,
            activePixelHeight: targetPixelH,
            description: "Stream scaled to \(targetPixelW)x\(targetPixelH)px"
        )
    }
}
