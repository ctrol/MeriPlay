import Foundation

/// 直播文本解析（L-01）：M3U 与 FongMi TXT 两种格式。
public enum LiveTextParser {
    /// 识别 M3U 播放列表（允许 BOM 与前导空行）
    public static func isM3U(_ text: String) -> Bool {
        let head = String(text.prefix(512))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        return head.hasPrefix("#EXTM3U")
    }

    /// TXT：`分组,#genre#` 声明分组；`频道名,urls#线路名1$线路名2`
    public static func parseTXT(_ text: String) -> [LiveGroup] {
        var groups: [LiveGroup] = []
        var currentName = "默认分组"
        var channels: [Channel] = []

        func flush() {
            if !channels.isEmpty {
                groups.append(LiveGroup(id: "txt:\(currentName)", name: currentName, channels: channels))
                channels = []
            }
        }

        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.hasPrefix("#") && !line.contains(",#genre#") {
                continue
            }
            let parts = line.split(separator: ",", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)

            if value == "#genre#" {
                flush()
                currentName = key
                continue
            }
            // 频道行：名称, url1#线路1#url2#线路2 …
            let urls = value.split(separator: "#")
            var pairs: [ChannelLine] = []
            var iterator = urls.makeIterator()
            while let token = iterator.next() {
                if let url = URL(string: String(token)), token.contains("://") {
                    let line = iterator.next().flatMap { String($0) } ?? "线路\(pairs.count + 1)"
                    pairs.append(ChannelLine(line: line, url: url))
                }
            }
            if !pairs.isEmpty {
                channels.append(Channel(id: "txt:\(currentName):\(key)", name: key, urls: pairs))
            }
        }
        flush()
        return groups
    }

    /// M3U：#EXTINF:-1 tvg-logo="…" group-title="分组",频道名 + URL 行
    public static func parseM3U(_ text: String) -> [LiveGroup] {
        var groups: [String: [Channel]] = [:]
        var pendingName: String?
        var pendingGroup = "默认分组"
        var pendingLogo: URL?

        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                pendingName = extractAttribute(from: line, afterLastComma: true)
                pendingGroup = extractAttribute(from: line, key: "group-title") ?? "默认分组"
                pendingLogo = extractAttribute(from: line, key: "tvg-logo").flatMap(URL.init(string:))
            } else if !line.isEmpty, !line.hasPrefix("#"), let name = pendingName,
                      let url = URL(string: line) {
                let channel = Channel(
                    id: "m3u:\(pendingGroup):\(name):\(url.absoluteString.hashValue)",
                    name: name,
                    urls: [ChannelLine(line: "线路1", url: url)],
                    logo: pendingLogo
                )
                groups[pendingGroup, default: []].append(channel)
                pendingName = nil
                pendingLogo = nil
            }
        }
        return groups
            .sorted { $0.key < $1.key }
            .map { LiveGroup(id: "m3u:\($0.key)", name: $0.key, channels: $0.value) }
    }

    static func extractAttribute(from line: String, key: String? = nil, afterLastComma: Bool = false) -> String? {
        if afterLastComma {
            return line.split(separator: ",", omittingEmptySubsequences: false).last
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard let key = key else { return nil }
        guard let range = line.range(of: "\(key)=\"") else { return nil }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
