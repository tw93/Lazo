import Darwin
import Foundation

public enum WakeError: Error, LocalizedError {
    case invalidMAC(String)
    case socketFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMAC(let raw):
            return "Invalid MAC address: '\(raw)' (expected format AA:BB:CC:DD:EE:FF)."
        case .socketFailed(let detail):
            return "Failed to send Wake-on-LAN packet: \(detail)"
        }
    }
}

public enum WakeController {
    public static func buildMagicPacket(macAddress: String) throws -> Data {
        let cleaned = macAddress
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: ":")
        let parts = cleaned.split(separator: ":")
        guard parts.count == 6 else {
            throw WakeError.invalidMAC(macAddress)
        }
        var macBytes: [UInt8] = []
        macBytes.reserveCapacity(6)
        for part in parts {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else {
                throw WakeError.invalidMAC(macAddress)
            }
            macBytes.append(byte)
        }

        var packet = Data(repeating: 0xFF, count: 6)
        packet.reserveCapacity(102)
        for _ in 0..<16 {
            packet.append(contentsOf: macBytes)
        }
        return packet
    }

    public static func sendWOL(macAddress: String, broadcastIP: String = "255.255.255.255", port: UInt16 = 9) throws {
        let packet = try buildMagicPacket(macAddress: macAddress)
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else {
            throw WakeError.socketFailed("socket() errno \(errno)")
        }
        defer { close(sock) }

        var broadcast: Int32 = 1
        guard setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw WakeError.socketFailed("setsockopt(SO_BROADCAST) errno \(errno)")
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, broadcastIP, &addr.sin_addr) == 1 else {
            throw WakeError.socketFailed("invalid broadcast ip \(broadcastIP)")
        }

        let sent = packet.withUnsafeBytes { rawBuf in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(sock, rawBuf.baseAddress, rawBuf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == packet.count else {
            throw WakeError.socketFailed("sendto() returned \(sent), errno \(errno)")
        }
    }

    /// Sends optional WOL packet and knocks on the device's configured hosts until SSH/remote port answers.
    public static func wakeAndWait(
        device: DeviceConfig,
        timeoutSeconds: Int = 45
    ) async -> (awake: Bool, host: String?, elapsedSeconds: Int) {
        let start = Date()
        if let mac = device.macAddress, !mac.isEmpty {
            try? sendWOL(macAddress: mac)
        }

        let deadline = start.addingTimeInterval(TimeInterval(max(3, timeoutSeconds)))
        var attempt = 0
        while Date() < deadline {
            attempt += 1
            let probe = await TCPProber.probeDevice(device, timeout: 1.5)
            if let host = probe.reachableHost {
                let elapsed = max(1, Int(Date().timeIntervalSince(start).rounded()))
                return (true, host, elapsed)
            }
            if attempt % 3 == 0, let mac = device.macAddress, !mac.isEmpty {
                try? sendWOL(macAddress: mac)
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return (false, nil, max(1, Int(Date().timeIntervalSince(start).rounded())))
    }
}
