import Foundation
import Network

public protocol PacketReceiverDelegate: AnyObject {
    func didReceivePacket(type: PacketType, payload: Data, from connection: NWConnection)
    func connectionStateDidChange(_ state: NWConnection.State)
}

/// Low-latency TCP (TCP_NODELAY) packet stream reader & writer over Apple's `Network` framework.
public final class PacketConnection {
    public let connection: NWConnection
    public weak var delegate: PacketReceiverDelegate?
    private var receiveBuffer = Data()
    private let queue = DispatchQueue(label: "com.macremote.network", qos: .userInteractive)

    public init(connection: NWConnection) {
        self.connection = connection
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            self.delegate?.connectionStateDidChange(state)
            if case .ready = state {
                self.readNextChunk()
            }
        }
        connection.start(queue: queue)
    }

    public func send(type: PacketType, payload: Data) {
        let framed = PacketFramer.encode(type: type, payload: payload)
        connection.send(content: framed, completion: .contentProcessed({ _ in }))
    }

    public func sendJSON<T: Encodable>(type: PacketType, value: T) {
        guard let framed = try? PacketFramer.encodeJSON(type: type, value: value) else { return }
        connection.send(content: framed, completion: .contentProcessed({ _ in }))
    }

    public func cancel() {
        connection.cancel()
    }

    private func readNextChunk() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.delegate?.connectionStateDidChange(.cancelled)
                return
            }
            self.readNextChunk()
        }
    }

    private func processBuffer() {
        while receiveBuffer.count >= 5 {
            let startIdx = receiveBuffer.startIndex
            let rawType = receiveBuffer[startIdx]
            let len0 = UInt32(receiveBuffer[startIdx + 1]) << 24
            let len1 = UInt32(receiveBuffer[startIdx + 2]) << 16
            let len2 = UInt32(receiveBuffer[startIdx + 3]) << 8
            let len3 = UInt32(receiveBuffer[startIdx + 4])
            let payloadLen = Int(len0 | len1 | len2 | len3)

            guard receiveBuffer.count >= 5 + payloadLen else {
                break
            }

            let payloadStart = startIdx + 5
            let payloadEnd = payloadStart + payloadLen
            let payload = receiveBuffer.subdata(in: payloadStart..<payloadEnd)
            receiveBuffer.removeSubrange(startIdx..<payloadEnd)

            if let packetType = PacketType(rawValue: rawType) {
                delegate?.didReceivePacket(type: packetType, payload: payload, from: connection)
            }
        }
    }
}

public struct VideoConfigPayload: Codable {
    public let sps: Data
    public let pps: Data

    public init(sps: Data, pps: Data) {
        self.sps = sps
        self.pps = pps
    }
}

/// Host Server running on the Mac mini.
/// Listens on TCP port (default 5950), advertises via Bonjour (`_macremote._tcp`),
/// matches client MacBook resolution dynamically, streams 60fps H.264 video,
/// and injects raw CGKeyCode keyboard events for 100% Jamo-safe Korean input.
public final class RemoteHostServer: VideoEncoderDelegate, PacketReceiverDelegate {
    public var onStatusLog: ((String) -> Void)?

    private var listener: NWListener?
    private var activeClient: PacketConnection?
    private let captureEncoder = ScreenCaptureAndEncoder()
    private var cachedConfig: VideoConfigPayload?
    private let serverQueue = DispatchQueue(label: "com.macremote.hostserver", qos: .userInteractive)

    public init() {
        captureEncoder.delegate = self
    }

    public func start(port: UInt16 = 5950) throws {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "MacRemote", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }

        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: Host.current().localizedName ?? "Mac mini", type: "_macremote._tcp")

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.log("호스트 서버 대기 중 (포트: \(port), Bonjour: _macremote._tcp)")
            case .failed(let err):
                self?.log("호스트 서버 오류: \(err.localizedDescription)")
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] newConn in
            guard let self = self else { return }
            self.acceptClient(newConn)
        }

        listener.start(queue: serverQueue)
        self.listener = listener

        Task {
            do {
                try await captureEncoder.startCapture(pixelWidth: 2560, pixelHeight: 1600)
                self.log("ScreenCaptureKit + VideoToolbox H.264 60fps 하드웨어 캡처 시작됨")
            } catch {
                self.log("화면 캡처 권한 필요 (시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹화): \(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        captureEncoder.stopCapture()
        activeClient?.cancel()
        activeClient = nil
        listener?.cancel()
        listener = nil
        DisplayResolutionManager.shared.restoreOriginalResolution()
        log("호스트 서버 중지 및 원래 디스플레이 해상도 복원 완료")
    }

    private func acceptClient(_ nwConn: NWConnection) {
        activeClient?.cancel()
        let packetConn = PacketConnection(connection: nwConn)
        packetConn.delegate = self
        activeClient = packetConn
        packetConn.start()
        log("클라이언트(맥북) 연결됨: \(nwConn.endpoint)")
    }

    public func connectionStateDidChange(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if let cfg = cachedConfig {
                activeClient?.sendJSON(type: .videoConfig, value: cfg)
            }
            captureEncoder.requestKeyframe()
            sendHostStatus(message: "연결됨 (Raw CGKeyCode 한글 자모분리 방지 활성)")
        case .cancelled, .failed:
            log("클라이언트 연결 종료 — 원래 맥미니 해상도로 복원합니다.")
            DisplayResolutionManager.shared.restoreOriginalResolution()
        default:
            break
        }
    }

    public func didReceivePacket(type: PacketType, payload: Data, from connection: NWConnection) {
        switch type {
        case .resolutionRequest:
            guard let req = try? JSONDecoder().decode(ResolutionRequestPayload.self, from: payload) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let match = DisplayResolutionManager.shared.matchClientResolution(req)
                self.log("해상도 자동 맞춤: \(match.description)")
                Task {
                    await self.captureEncoder.updateResolution(pixelWidth: match.activePixelWidth, pixelHeight: match.activePixelHeight)
                    self.captureEncoder.requestKeyframe()
                    self.sendHostStatus(message: match.description)
                }
            }

        case .keyEvent:
            guard let keyPayload = try? JSONDecoder().decode(KeyEventPayload.self, from: payload) else { return }
            DispatchQueue.main.async { [weak self] in
                KoreanIMESafeInputEngine.shared.injectKeyEvent(keyPayload)
                if keyPayload.isIMEToggle && keyPayload.isKeyDown {
                    let currentIME = KoreanIMESafeInputEngine.shared.currentInputSourceDisplayName()
                    self?.log("원격 한/영 전환됨 -> \(currentIME)")
                    self?.sendHostStatus(message: "입력기 전환: \(currentIME)")
                }
            }

        case .mouseEvent:
            guard let mousePayload = try? JSONDecoder().decode(MouseEventPayload.self, from: payload) else { return }
            KoreanIMESafeInputEngine.shared.injectMouseEvent(mousePayload)

        case .scrollEvent:
            guard let scrollPayload = try? JSONDecoder().decode(ScrollEventPayload.self, from: payload) else { return }
            KoreanIMESafeInputEngine.shared.injectScrollEvent(scrollPayload)

        case .imeSyncRequest:
            DispatchQueue.main.async { [weak self] in
                let newIME = KoreanIMESafeInputEngine.shared.toggleHostKoreanEnglishInputSource()
                self?.log("원격 한/영 전환 요청 처리 -> \(newIME)")
                self?.sendHostStatus(message: "입력기 전환: \(newIME)")
            }

        default:
            break
        }
    }

    public func videoEncoderDidOutputConfig(sps: Data, pps: Data) {
        let cfg = VideoConfigPayload(sps: sps, pps: pps)
        cachedConfig = cfg
        activeClient?.sendJSON(type: .videoConfig, value: cfg)
    }

    public func videoEncoderDidOutputFrame(naluData: Data, isKeyframe: Bool) {
        activeClient?.send(type: .videoFrame, payload: naluData)
    }

    private func sendHostStatus(message: String) {
        let status = StatusUpdatePayload(
            hostResolution: DisplayResolutionManager.shared.currentResolutionSummary(),
            hostInputSource: KoreanIMESafeInputEngine.shared.currentInputSourceDisplayName(),
            message: message
        )
        activeClient?.sendJSON(type: .statusUpdate, value: status)
    }

    private func log(_ msg: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusLog?(msg)
        }
    }
}
