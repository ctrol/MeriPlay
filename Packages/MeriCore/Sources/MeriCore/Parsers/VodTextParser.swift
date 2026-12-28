import Foundation

/// FongMi `vod_play_url` 文本协议解析：多线路以 `$$$` 分隔，线路名在 `vod_play_from`，
/// 集与集以 `#` 分隔，集名与地址以 `$` 分隔。
public enum VodTextParser {
    /// 返回 [线路名: [(集名, 原始地址)]]
    public static func parseLines(playFrom: String, playURL: String,
                                  sourceId: String, originId: String) -> [String: [(name: String, raw: String)]] {
        let lineNames = playFrom.components(separatedBy: "$$$").map { $0.trimmingCharacters(in: .whitespaces) }
        let lineBlocks = playURL.components(separatedBy: "$$$")
        var out: [String: [(String, String)]] = [:]

        for (index, block) in lineBlocks.enumerated() {
            let lineName = index < lineNames.count && !lineNames[index].isEmpty
                ? lineNames[index]
                : "线路\(index + 1)"
            let episodes = block
                .components(separatedBy: "#")
                .compactMap { ep -> (String, String)? in
                    let parts = ep.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2 else { return nil }
                    let name = String(parts[0]).trimmingCharacters(in: .whitespaces)
                    let raw = String(parts[1])
                    guard !name.isEmpty, !raw.isEmpty else { return nil }
                    return (name, raw)
                }
            if !episodes.isEmpty {
                out[lineName] = episodes
            }
        }
        return out.mapValues { $0.map { (name: $0.0, raw: $0.1) } }
    }

    /// 将线路字典转换为统一 Episode 映射
    public static func episodes(from lines: [String: [(name: String, raw: String)]],
                                sourceId: String, originId: String) -> [String: [Episode]] {
        var out: [String: [Episode]] = [:]
        for (lineName, eps) in lines {
            out[lineName] = eps.map {
                Episode(sourceId: sourceId, originId: originId,
                        name: $0.name, lineName: lineName, raw: $0.raw)
            }
        }
        return out
    }

    /// 处理 CatVod `playerContent` 返回的 play url（可能为 jx: / parse: 前缀）
    public static func resolvePlayURL(_ raw: String, parses: [FongMiParse]) -> (url: URL?, needsParse: Bool, parser: String?) {
        if raw.hasPrefix("jx:") {
            let name = String(raw.dropFirst(3))
            if let parser = parses.first(where: { $0.name == name }),
               let url = URL(string: parser.url) {
                return (url, true, name)
            }
            return (nil, true, name)
        }
        if raw.hasPrefix("parse:") {
            let payload = String(raw.dropFirst(6))
            return (URL(string: payload), true, nil)
        }
        return (URL(string: raw), false, nil)
    }
}
