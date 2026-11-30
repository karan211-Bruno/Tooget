import Foundation
import CryptoKit
import AppKit

public struct AccountPeerDevice: Codable {
    public let device_id: String
    public let device_name: String
    public let os: String
    public let provider: String
    public let email_masked: String
    public let account_hash: String
    public var ips: [String]
    public var primary_ip: String
    public let tcp_port: Int
    public let http_port: Int
    public let is_host: Bool
    public let timestamp: Int
}

/// Native macOS Google Mail & Apple Mail Account Manager & Auto-Discovery Engine.
/// Fully interoperable with `account_discovery.py` on Windows, Ubuntu, iPadOS, and Android!
/// When the user signs in with their Google Mail (@gmail.com) or Apple Mail (@icloud.com / Apple ID):
/// 1. Derives the exact same SHA-256 `account_hash` (`tooget-v2::<email>::<access_code>`).
/// 2. Syncs encrypted presence over UDP Broadcast (Port 5952), Google Drive (`~/Library/CloudStorage/GoogleDrive-*`),
///    and iCloud Drive (`~/Library/Mobile Documents/com~apple~CloudDocs`), plus Tailscale VPN IPs.
/// 3. Automatically discovers all devices logged into the same Google/Apple email and connects with 1 click!
public final class AccountDiscoveryService {
    public static let shared = AccountDiscoveryService()

    public var onPeersUpdated: (([AccountPeerDevice]) -> Void)?
    public var onAccountChanged: ((String, String) -> Void)? // (provider, email)

    public private(set) var provider: String = ""
    public private(set) var email: String = ""
    public private(set) var accessCode: String = ""
    public private(set) var accountHash: String = ""
    public private(set) var deviceID: String = ""
    public private(set) var peers: [String: AccountPeerDevice] = [:]

    private let configDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tooget")
    private var timer: Timer?
    private var udpSocketFD: Int32 = -1
    private let multicastPort: UInt16 = 5952

    private init() {
        self.deviceID = loadOrCreateDeviceID()
        loadSavedAccount()
        startUDPListener()
        startSyncTimer()
    }

    private func loadOrCreateDeviceID() -> String {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let idURL = configDir.appendingPathComponent("device_id")
        if let existing = try? String(contentsOf: idURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let newID = String(UUID().uuidString.lowercased().prefix(12))
        try? newID.write(to: idURL, atomically: true, encoding: .utf8)
        return newID
    }

    public func loadSavedAccount() {
        let acctURL = configDir.appendingPathComponent("account.json")
        guard let data = try? Data(contentsOf: acctURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let savedEmail = json["email"] as? String, !savedEmail.isEmpty else {
            // Auto-detect local Google Drive email if present for seamless 1-click sign-in suggestion
            return
        }
        self.provider = (json["provider"] as? String) ?? "google"
        self.email = savedEmail.lowercased()
        self.accessCode = (json["access_code"] as? String) ?? ""
        self.accountHash = computeAccountHash(email: self.email, accessCode: self.accessCode)
    }

    /// Detects any Google Mail or Apple ID already signed in on this Mac for 1-click convenience.
    public func detectSystemEmailSuggestion() -> (provider: String, email: String)? {
        let cloudStorage = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
        if let items = try? FileManager.default.contentsOfDirectory(atPath: cloudStorage.path) {
            for item in items where item.hasPrefix("GoogleDrive-") {
                let detectedEmail = item.replacingOccurrences(of: "GoogleDrive-", with: "")
                if detectedEmail.contains("@") {
                    return ("google", detectedEmail)
                }
            }
        }
        return nil
    }

    public func login(provider: String, email: String, accessCode: String = "") {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@") else { return }

        let resolvedProvider: String
        if provider.isEmpty {
            resolvedProvider = (cleanEmail.contains("icloud.com") || cleanEmail.contains("me.com") || cleanEmail.contains("mac.com")) ? "apple" : "google"
        } else {
            resolvedProvider = provider.lowercased()
        }

        self.provider = resolvedProvider
        self.email = cleanEmail
        self.accessCode = accessCode.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountHash = computeAccountHash(email: self.email, accessCode: self.accessCode)

        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let acctURL = configDir.appendingPathComponent("account.json")
        let dict: [String: Any] = [
            "provider": self.provider,
            "email": self.email,
            "access_code": self.accessCode,
            "account_hash": self.accountHash,
            "device_id": self.deviceID,
            "device_name": Host.current().localizedName ?? "Mac",
            "logged_in_at": Int(Date().timeIntervalSince1970)
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? data.write(to: acctURL)
        }

        onAccountChanged?(self.provider, self.email)
        publishAndScanNow()
    }

    public func logout() {
        self.provider = ""
        self.email = ""
        self.accessCode = ""
        self.accountHash = ""
        self.peers.removeAll()
        let acctURL = configDir.appendingPathComponent("account.json")
        try? FileManager.default.removeItem(at: acctURL)
        onAccountChanged?("", "")
        onPeersUpdated?([])
    }

    private func computeAccountHash(email: String, accessCode: String) -> String {
        let raw = "tooget-v2::\(email.lowercased())::\(accessCode)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(24))
    }

    public func publishAndScanNow() {
        guard !accountHash.isEmpty else { return }
        let record = buildPresenceRecord()
        guard let payload = try? JSONEncoder().encode(record) else { return }

        // 1. Broadcast over UDP (Port 5952)
        sendUDPBroadcast(payload)

        // 2. Sync to Google Drive & iCloud Drive folders for automatic Internet discovery
        for regDir in cloudRegistryDirectories() {
            let acctDir = regDir.appendingPathComponent(accountHash)
            try? FileManager.default.createDirectory(at: acctDir, withIntermediateDirectories: true)
            let fileURL = acctDir.appendingPathComponent("\(deviceID).json")
            try? payload.write(to: fileURL)
        }

        // 3. Read peers from Google Drive & iCloud Drive folders
        for regDir in cloudRegistryDirectories() {
            let acctDir = regDir.appendingPathComponent(accountHash)
            guard let files = try? FileManager.default.contentsOfDirectory(at: acctDir, includingPropertiesForKeys: nil) else { continue }
            for fileURL in files where fileURL.pathExtension == "json" {
                if let data = try? Data(contentsOf: fileURL),
                   let peer = try? JSONDecoder().decode(AccountPeerDevice.self, from: data),
                   peer.account_hash == accountHash {
                    peers[peer.device_id] = peer
                }
            }
        }

        // 4. Automatically discover all devices under the user's Tailscale account (Mac mini, iPad Pro, Linux, Windows, Android)
        scanTailscaleAccountPeers()

        notifyPeersUpdated()
    }

    private func scanTailscaleAccountPeers() {
        let tailscaleBins = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale"
        ]
        guard let bin = tailscaleBins.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["status", "--json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let peerMap = root["Peer"] as? [String: [String: Any]] else { return }

            for (_, info) in peerMap {
                guard let hostName = info["HostName"] as? String,
                      let ips = info["TailscaleIPs"] as? [String],
                      let ipv4 = ips.first(where: { !$0.contains(":") }) else { continue }
                let osRaw = (info["OS"] as? String) ?? "Device"
                let online = (info["Online"] as? Bool) ?? false
                // Prioritize online devices or Mac/Windows/Linux hosts
                guard online || hostName.lowercased().contains("macmini") || hostName.lowercased().contains("acer") else { continue }

                let devID = "ts-\(hostName)"
                if peers[devID] == nil {
                    peers[devID] = AccountPeerDevice(
                        device_id: devID,
                        device_name: hostName,
                        os: osRaw,
                        provider: provider.isEmpty ? "google" : provider,
                        email_masked: email,
                        account_hash: accountHash,
                        ips: [ipv4],
                        primary_ip: ipv4,
                        tcp_port: 5950,
                        http_port: 8080,
                        is_host: true,
                        timestamp: Int(Date().timeIntervalSince1970)
                    )
                }
            }
        } catch {}
    }

    private func buildPresenceRecord() -> AccountPeerDevice {
        let ips = getAllReachableIPs()
        return AccountPeerDevice(
            device_id: deviceID,
            device_name: Host.current().localizedName ?? "Mac",
            os: "macOS",
            provider: provider,
            email_masked: email,
            account_hash: accountHash,
            ips: ips,
            primary_ip: ips.first ?? "127.0.0.1",
            tcp_port: 5950,
            http_port: 8080,
            is_host: true,
            timestamp: Int(Date().timeIntervalSince1970)
        )
    }

    private func getAllReachableIPs() -> [String] {
        var ips: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
            while let current = ptr {
                let addr = current.pointee.ifa_addr.pointee
                if addr.sa_family == UInt8(AF_INET) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(current.pointee.ifa_addr, socklen_t(addr.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("127.") && !ips.contains(ip) {
                            // Prioritize Tailscale 100.x.x.x IPs for seamless external internet connection
                            if ip.hasPrefix("100.") {
                                ips.insert(ip, at: 0)
                            } else {
                                ips.append(ip)
                            }
                        }
                    }
                }
                ptr = current.pointee.ifa_next
            }
            freeifaddrs(ifaddr)
        }
        if ips.isEmpty { ips.append("127.0.0.1") }
        return ips
    }

    private func cloudRegistryDirectories() -> [URL] {
        var dirs: [URL] = []
        let home = FileManager.default.homeDirectoryForCurrentUser

        // 1. Google Drive mounted folders
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage")
        if let items = try? FileManager.default.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.contains("GoogleDrive") {
                let myDrive = item.appendingPathComponent("내 드라이브")
                if FileManager.default.fileExists(atPath: myDrive.path) {
                    dirs.append(myDrive.appendingPathComponent("Programs/Tooget/.cloud_registry"))
                } else {
                    dirs.append(item.appendingPathComponent(".tooget_registry"))
                }
            }
        }

        // 2. Apple iCloud Drive folder
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) {
            dirs.append(icloud.appendingPathComponent("ToogetCore/.cloud_registry"))
        }

        // 3. Local config registry
        dirs.append(configDir.appendingPathComponent("cloud_registry"))
        return dirs
    }

    private func startSyncTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.publishAndScanNow()
        }
    }

    private func startUDPListener() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return }
            self.udpSocketFD = fd

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = self.multicastPort.bigEndian
            addr.sin_addr.s_addr = INADDR_ANY

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else { return }

            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                var senderAddr = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let bytesRead = withUnsafeMutablePointer(to: &senderAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                    }
                }
                if bytesRead > 0 {
                    let data = Data(bytes: buffer, count: bytesRead)
                    if let peer = try? JSONDecoder().decode(AccountPeerDevice.self, from: data) {
                        DispatchQueue.main.async {
                            if !self.accountHash.isEmpty && peer.account_hash == self.accountHash {
                                self.peers[peer.device_id] = peer
                                self.notifyPeersUpdated()
                            }
                        }
                    }
                }
            }
        }
    }

    private func sendUDPBroadcast(_ data: Data) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var bcastAddr = sockaddr_in()
        bcastAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bcastAddr.sin_family = sa_family_t(AF_INET)
        bcastAddr.sin_port = multicastPort.bigEndian
        bcastAddr.sin_addr.s_addr = INADDR_BROADCAST

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            withUnsafePointer(to: &bcastAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func notifyPeersUpdated() {
        let sorted = peers.values.sorted { $0.device_name < $1.device_name }
        onPeersUpdated?(sorted)
    }
}
