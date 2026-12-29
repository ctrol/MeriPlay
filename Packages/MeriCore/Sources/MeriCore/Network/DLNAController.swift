import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

// MARK: - 局域网 DLNA / UPnP 投播（P2 / M5-2，纯 Foundation + POSIX，无第三方依赖）

public struct DLNADevice: Identifiable, Hashable, Sendable {
    public var id: String { usn }
    public var name: String
    public var usn: String
    public var location: URL
    public var controlURL: URL

    public init(name: String, usn: String, location: URL, controlURL: URL) {
        self.name = name
        self.usn = usn
        self.location = location
        self.controlURL = controlURL
    }
}

public enum DLNAError: LocalizedError, Equatable {
    case noDevices
    case badStatus(Int)
    case privateNetworkOnly
    case invalidDescription

    public var errorDescription: String? {
        switch self {
        case .noDevices: return "未发现局域网 DLNA 渲染设备"
        case .badStatus(let code): return "DLNA 设备返回 HTTP \(code)"
        case .privateNetworkOnly: return "仅允许向局域网私网设备投播"
        case .invalidDescription: return "设备描述缺少 AVTransport 控制地址"
        }
    }
}

/// SSDP M-SEARCH 设备发现：只接受局域网私网地址，避免向公网发送发现或控制报文。
public final class DLNADiscoverer: @unchecked Sendable {
    public init() {}

    public static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    /// 发送 SSDP M-SEARCH 并读取响应中的 LOCATION，再并发读取设备描述。
    public func discover(timeout: TimeInterval = 2.0) async -> [DLNADevice] {
        let locations = await Task.detached(priority: .utility) {
            Self.ssdpSearch(timeout: timeout)
        }.value
        guard !locations.isEmpty else { return [] }

        let descriptions = await withTaskGroup(of: DLNADevice?.self) { group in
            for url in locations {
                group.addTask {
                    await Self.readDescription(location: url)
                }
            }
            var out: [DLNADevice] = []
            for await device in group {
                if let device { out.append(device) }
            }
            return out
        }
        return descriptions
            .sorted { $0.name < $1.name }
            .reduce(into: [DLNADevice]()) { acc, device in
                if !acc.contains(where: { $0.usn == device.usn }) { acc.append(device) }
            }
    }

    private static func ssdpSearch(timeout: TimeInterval) -> [URL] {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        #endif
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var ttl: UInt8 = 2
        setsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        var timeoutVal = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutVal, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("239.255.255.250"))

        let message = "M-SEARCH * HTTP/1.1\r\n"
            + "HOST: 239.255.255.250:1900\r\n"
            + "MAN: \"ssdp:discover\"\r\n"
            + "MX: 1\r\n"
            + "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        message.withCString { cstr in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    _ = sendto(fd, cstr, strlen(cstr), 0, sockPtr,
                               socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var urls: [URL] = []
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [CChar](repeating: 0, count: 2048)
        while Date() < deadline {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &from) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Int(recvfrom(fd, &buffer, buffer.count - 1, 0, sockPtr, &fromLen))
                }
            }
            guard received > 0 else { continue }
            let rawIP = String(cString: inet_ntoa(from.sin_addr))
            guard isPrivateHost(rawIP) else { continue }
            let text = String(decoding: buffer[0..<received].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            for line in text.split(separator: "\r\n") {
                if line.uppercased().hasPrefix("LOCATION:"),
                   let url = URL(string: line.dropFirst("LOCATION:".count).trimmingCharacters(in: CharacterSet.whitespaces)) {
                    urls.append(url)
                }
            }
        }
        return Array(Set(urls))
    }

    private static func readDescription(location: URL) async -> DLNADevice? {
        guard let host = location.host, isPrivateHost(host) else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: location),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let xml = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        guard let friendly = extractTag("friendlyName", from: xml),
              let controlPath = extractTag("controlURL", from: xml),
              let controlURL = URL(string: controlPath, relativeTo: location) else {
            return nil
        }
        let usn = extractTag("UDN", from: xml) ?? location.absoluteString
        return DLNADevice(name: friendly, usn: usn, location: location, controlURL: controlURL)
    }

    static func extractTag(_ name: String, from xml: String) -> String? {
        guard let start = xml.range(of: "<\(name)>", options: .caseInsensitive) else { return nil }
        let rest = xml[start.upperBound...]
        guard let end = rest.range(of: "</\(name)>", options: .caseInsensitive) else { return nil }
        return String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// UPnP AVTransport SOAP 控制：仅面向已发现的局域网私网渲染设备。
public final class DLNAController: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: config)
        }
    }

    public func setAVTransportURI(device: DLNADevice, url: URL, title: String = "") async throws {
        let metadata = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\">"
            + "<item id=\"0\" parentID=\"-1\" restricted=\"1\">"
            + "<dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\(escape(title.isEmpty ? "MeriPlay" : title))</dc:title>"
            + "<upnp:class xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">object.item.videoItem</upnp:class>"
            + "<res protocolInfo=\"http-get:*:video/*:DLNA.ORG_OP=01\">\(escape(url.absoluteString))</res>"
            + "</item></DIDL-Lite>"
        let body = soapBody(action: "SetAVTransportURI", args:
            "<InstanceID>0</InstanceID>"
            + "<CurrentURI>\(escape(url.absoluteString))</CurrentURI>"
            + "<CurrentURIMetaData>\(escape(metadata))</CurrentURIMetaData>")
        try await call(device: device, action: "SetAVTransportURI", body: body)
    }

    public func play(device: DLNADevice) async throws {
        try await simpleAction("Play", device: device)
    }

    public func pause(device: DLNADevice) async throws {
        try await simpleAction("Pause", device: device)
    }

    public func stop(device: DLNADevice) async throws {
        try await simpleAction("Stop", device: device)
    }

    private func simpleAction(_ action: String, device: DLNADevice) async throws {
        let body = soapBody(action: action, args: "<InstanceID>0</InstanceID><Speed>1</Speed>")
        try await call(device: device, action: action, body: body)
    }

    private func call(device: DLNADevice, action: String, body: String) async throws {
        guard let host = device.controlURL.host, DLNADiscoverer.isPrivateHost(host) else {
            throw DLNAError.privateNetworkOnly
        }
        var request = URLRequest(url: device.controlURL)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"",
                         forHTTPHeaderField: "SOAPACTION")
        request.httpBody = body.data(using: .utf8)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw DLNAError.badStatus(http.statusCode) }
    }

    private func soapBody(action: String, args: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" "
            + "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:\(action) xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">"
            + args
            + "</u:\(action)></s:Body></s:Envelope>"
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
