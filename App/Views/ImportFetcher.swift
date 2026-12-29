import Foundation
import MeriCore

/// 导入页 URL 拉取（M5-1）：仅允许 https 或局域网私网，2MB 上限。
/// 用户显式粘贴的订阅/清单地址视为一次性授权导入，不写入全局白名单。
enum ImportFetcher {
    static let maxBytes = 2 * 1024 * 1024
    /// GuoApp zip 包上限（与 ZipArchiveReader.maxArchiveBytes 一致）
    static let zipMaxBytes = 8 * 1024 * 1024

    enum FetchError: LocalizedError {
        case insecureURL
        case badStatus(Int)
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .insecureURL: return "仅允许 HTTPS 或局域网私网地址"
            case .badStatus(let code): return "下载失败：HTTP \(code)"
            case .tooLarge: return "文件超出导入大小上限"
            }
        }
    }

    static func isImportURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://")
    }

    static func loadData(_ text: String, maxBytes limit: Int = maxBytes) async throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ModuleUpdateChecker.isAllowedURL(url) else {
            throw FetchError.insecureURL
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw FetchError.badStatus(http.statusCode) }
        guard data.count <= limit else { throw FetchError.tooLarge }
        return data
    }

    static func load(_ text: String) async throws -> String {
        let data = try await loadData(text)
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}
