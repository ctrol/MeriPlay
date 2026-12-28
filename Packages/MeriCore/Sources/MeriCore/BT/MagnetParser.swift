import Foundation

/// magnet: URI 解析（T-01）：btih 信息哈希、显示名 dn、Tracker 列表 tr。
/// 纯字符串逻辑，离线可测。
public enum MagnetParser {
    public struct Magnet: Equatable, Sendable {
        public var infoHash: String      // 十六进制小写
        public var displayName: String?
        public var trackers: [String]
        public var isBase32: Bool

        public init(infoHash: String, displayName: String?, trackers: [String], isBase32: Bool) {
            self.infoHash = infoHash
            self.displayName = displayName
            self.trackers = trackers
            self.isBase32 = isBase32
        }
    }

    public static func parse(_ text: String) throws -> Magnet {
        guard text.lowercased().hasPrefix("magnet:?") else {
            throw MagnetError.invalidScheme
        }
        let query = String(text.dropFirst("magnet:?".count))
        var infoHash: String?
        var name: String?
        var trackers: [String] = []
        var base32 = false

        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = String(kv[0]).lowercased()
            let rawValue = String(kv[1]).removingPercentEncoding ?? String(kv[1])

            switch key {
            case "xt":
                // urn:btih:<hex40 或 base32-32>
                let token = rawValue.lowercased()
                guard token.hasPrefix("urn:btih:") else { continue }
                let hash = String(token.dropFirst("urn:btih:".count))
                if hash.count == 40, hash.allSatisfy({ $0.isHexDigit }) {
                    infoHash = hash
                    base32 = false
                } else if hash.count == 32 {
                    // Base32 → hex
                    guard let decoded = base32Decode(String(hash)) else {
                        throw MagnetError.invalidHash(hash)
                    }
                    infoHash = decoded.map { String(format: "%02x", $0) }.joined()
                    base32 = true
                } else {
                    throw MagnetError.invalidHash(hash)
                }
            case "dn":
                name = rawValue
            case "tr":
                trackers.append(rawValue)
            default:
                continue
            }
        }

        guard let hash = infoHash, !hash.isEmpty else {
            throw MagnetError.missingHash
        }
        return Magnet(infoHash: hash, displayName: name, trackers: trackers, isBase32: base32)
    }

    public enum MagnetError: Error, LocalizedError, Equatable {
        case invalidScheme
        case missingHash
        case invalidHash(String)

        public var errorDescription: String? {
            switch self {
            case .invalidScheme: return "不是合法的 magnet: 链接"
            case .missingHash: return "磁力链接缺少 btih 信息哈希"
            case .invalidHash(let h): return "信息哈希格式非法：\(h)"
            }
        }
    }

    // MARK: - RFC 4648 Base32（磁力 base32 btih 解码用）

    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func base32Decode(_ input: String) -> [UInt8]? {
        let clean = input.uppercased().filter { $0 != "=" }
        guard clean.allSatisfy({ alphabet.contains($0) }) else { return nil }
        var bits = 0
        var value = 0
        var output: [UInt8] = []
        for ch in clean {
            guard let index = alphabet.firstIndex(of: ch) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                output.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return output
    }
}
