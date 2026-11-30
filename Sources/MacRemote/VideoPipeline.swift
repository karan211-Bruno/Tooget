import Foundation
import ScreenCaptureKit
import VideoToolbox
import CoreMedia
import CoreVideo
import AppKit

public protocol VideoEncoderDelegate: AnyObject {
    func videoEncoderDidOutputConfig(sps: Data, pps: Data)
    func videoEncoderDidOutputFrame(naluData: Data, isKeyframe: Bool)
}

/// Ultra-low-latency hardware-accelerated H.264 encoder & ScreenCaptureKit engine for the Mac mini Host.
public final class ScreenCaptureAndEncoder: NSObject, SCStreamOutput, SCStreamDelegate {
    public weak var delegate: VideoEncoderDelegate?

    private var stream: SCStream?
    private var compressionSession: VTCompressionSession?
    private let captureQueue = DispatchQueue(label: "com.macremote.captureQueue", qos: .userInteractive)
    private var currentWidth: Int = 1920
    private var currentHeight: Int = 1200
    private var forceNextKeyframe: Bool = true

    public override init() {
        super.init()
    }

    public func startCapture(pixelWidth: Int, pixelHeight: Int) async throws {
        let alignedW = max(640, (pixelWidth / 2) * 2)
        let alignedH = max(480, (pixelHeight / 2) * 2)
        self.currentWidth = alignedW
        self.currentHeight = alignedH

        try setupCompressionSession(width: alignedW, height: alignedH)

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let mainDisplay = content.displays.first else {
            throw NSError(domain: "MacRemote", code: -1, userInfo: [NSLocalizedDescriptionKey: "디스플레이를 찾을 수 없습니다."])
        }

        let filter = SCContentFilter(display: mainDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = alignedW
        config.height = alignedH
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60) // 60 FPS
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.queueDepth = 3

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await scStream.startCapture()
        self.stream = scStream
    }

    /// Dynamically updates the capture stream and encoder resolution without dropping the connection
    /// when the user resizes their MacBook window or toggles fullscreen.
    public func updateResolution(pixelWidth: Int, pixelHeight: Int) async {
        let alignedW = max(640, (pixelWidth / 2) * 2)
        let alignedH = max(480, (pixelHeight / 2) * 2)
        guard alignedW != currentWidth || alignedH != currentHeight else { return }

        currentWidth = alignedW
        currentHeight = alignedH

        captureQueue.sync {
            try? setupCompressionSession(width: alignedW, height: alignedH)
            forceNextKeyframe = true
        }

        if let activeStream = stream {
            let config = SCStreamConfiguration()
            config.width = alignedW
            config.height = alignedH
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.showsCursor = true
            config.queueDepth = 3
            try? await activeStream.updateConfiguration(config)
        }
    }

    public func requestKeyframe() {
        forceNextKeyframe = true
    }

    public func stopCapture() {
        if let activeStream = stream {
            Task {
                try? await activeStream.stopCapture()
            }
            stream = nil
        }
        captureQueue.sync {
            if let session = compressionSession {
                VTCompressionSessionInvalidate(session)
                compressionSession = nil
            }
        }
    }

    private func setupCompressionSession(width: Int, height: Int) throws {
        if let existing = compressionSession {
            VTCompressionSessionInvalidate(existing)
            compressionSession = nil
        }

        let encoderSpec: CFDictionary = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: kCFBooleanTrue!,
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: kCFBooleanTrue!
        ] as CFDictionary

        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: compressionOutputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )

        guard status == noErr, let session = session else {
            throw NSError(domain: "MacRemote.VideoToolbox", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed (\(status))"])
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 120 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 60 as CFNumber)
        // High bitrate for crisp Korean text & Retina UI (25 Mbps default)
        let bitRate = max(12_000_000, min(40_000_000, width * height * 6))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)

        VTCompressionSessionPrepareToEncodeFrames(session)
        self.compressionSession = session
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRaw = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let session = compressionSession else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)

        var frameProps: CFDictionary? = nil
        if forceNextKeyframe {
            forceNextKeyframe = false
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: kCFBooleanTrue!] as CFDictionary
        }

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: imageBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProps,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    fileprivate func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]] else {
            return
        }
        let isKeyframe = !(attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var spsSize: Int = 0
            var spsCount: Int = 0
            var spsPointer: UnsafePointer<UInt8>?
            var ppsSize: Int = 0
            var ppsCount: Int = 0
            var ppsPointer: UnsafePointer<UInt8>?

            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPointer, parameterSetSizeOut: &spsSize, parameterSetCountOut: &spsCount, nalUnitHeaderLengthOut: nil) == noErr,
               CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsSize, parameterSetCountOut: &ppsCount, nalUnitHeaderLengthOut: nil) == noErr,
               let spsPtr = spsPointer, let ppsPtr = ppsPointer {
                let spsData = Data(bytes: spsPtr, count: spsSize)
                let ppsData = Data(bytes: ppsPtr, count: ppsSize)
                delegate?.videoEncoderDidOutputConfig(sps: spsData, pps: ppsData)
            }
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPointer)
        guard status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength > 0 else { return }

        var payload = Data(capacity: totalLength + 1)
        payload.append(isKeyframe ? 1 : 0)
        payload.append(Data(bytes: ptr, count: totalLength))
        delegate?.videoEncoderDidOutputFrame(naluData: payload, isKeyframe: isKeyframe)
    }
}

private let compressionOutputCallback: VTCompressionOutputCallback = { (outputCallbackRefCon, _, status, _, sampleBuffer) in
    guard status == noErr,
          let sampleBuffer = sampleBuffer,
          CMSampleBufferDataIsReady(sampleBuffer),
          let refCon = outputCallbackRefCon else {
        return
    }
    let encoder = Unmanaged<ScreenCaptureAndEncoder>.fromOpaque(refCon).takeUnretainedValue()
    encoder.handleEncodedSampleBuffer(sampleBuffer)
}

/// Hardware-accelerated H.264 decoder for the MacBook Client.
public final class HardwareVideoDecoder {
    public var onFrameDecoded: ((CVPixelBuffer) -> Void)?

    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?

    public init() {}

    public func configure(sps: Data, pps: Data) {
        sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsBase = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsRaw.bindMemory(to: UInt8.self).baseAddress else { return }

                let pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                let sizes: [Int] = [sps.count, pps.count]

                var newFormatDesc: CMFormatDescription?
                let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newFormatDesc
                )

                guard status == noErr, let desc = newFormatDesc else { return }

                if decompressionSession != nil,
                   let existingDesc = formatDescription,
                   CMFormatDescriptionEqual(existingDesc, otherFormatDescription: desc) {
                    return
                }

                if let existingSession = decompressionSession {
                    VTDecompressionSessionInvalidate(existingSession)
                    decompressionSession = nil
                }

                self.formatDescription = desc

                let destAttrs: CFDictionary = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: kCFBooleanTrue!,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
                ] as CFDictionary

                var callbackRecord = VTDecompressionOutputCallbackRecord(
                    decompressionOutputCallback: decompressionOutputCallback,
                    decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
                )

                var session: VTDecompressionSession?
                VTDecompressionSessionCreate(
                    allocator: kCFAllocatorDefault,
                    formatDescription: desc,
                    decoderSpecification: nil,
                    imageBufferAttributes: destAttrs,
                    outputCallback: &callbackRecord,
                    decompressionSessionOut: &session
                )
                self.decompressionSession = session
            }
        }
    }

    public func decodeFramePacket(_ packet: Data) {
        guard packet.count > 1,
              let formatDesc = formatDescription,
              let session = decompressionSession else { return }

        let avccData = packet.subdata(in: 1..<packet.count)
        let length = avccData.count

        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return }

        avccData.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
            }
        }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = length
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard sbStatus == noErr, let sample = sampleBuffer else { return }

        var infoFlags = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )
    }

    fileprivate func didDecodeImageBuffer(_ imageBuffer: CVPixelBuffer) {
        onFrameDecoded?(imageBuffer)
    }
}

private let decompressionOutputCallback: VTDecompressionOutputCallback = { (decompressionOutputRefCon, _, status, _, imageBuffer, _, _) in
    guard status == noErr,
          let pixelBuffer = imageBuffer,
          let refCon = decompressionOutputRefCon else { return }
    let decoder = Unmanaged<HardwareVideoDecoder>.fromOpaque(refCon).takeUnretainedValue()
    decoder.didDecodeImageBuffer(pixelBuffer)
}
