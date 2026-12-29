import Foundation

/// EPG 拉取客户端（M5-2）：经白名单网络获取 XMLTV / JSON 节目单。
public final class EPGClient: @unchecked Sendable {
    private let network: WhitelistNetworkClient

    public init(network: WhitelistNetworkClient) {
        self.network = network
    }

    public func fetch(url: URL, whitelist: HostsWhitelist,
                      fallbackChannelID: String = "") async throws -> [EPGProgram] {
        let (data, response) = try await network.fetch(url: url, whitelist: whitelist)
        guard (200..<300).contains(response.statusCode) else {
            throw EPGError.httpStatus(response.statusCode)
        }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        let programs = EPGParser.parse(text, fallbackChannelID: fallbackChannelID)
        guard !programs.isEmpty else { throw EPGError.emptySchedule }
        return programs
    }
}

public enum EPGError: LocalizedError, Equatable {
    case httpStatus(Int)
    case emptySchedule

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "EPG 返回 HTTP \(code)"
        case .emptySchedule: return "EPG 节目单为空或格式不支持"
        }
    }
}
