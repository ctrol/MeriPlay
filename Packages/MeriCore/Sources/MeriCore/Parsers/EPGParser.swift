import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// EPG 节目条目（L-01 高阶，M5-2）：XMLTV 与轻量 JSON 统一模型。
public struct EPGProgram: Codable, Hashable, Sendable {
    public var channelID: String
    public var title: String
    public var start: Date
    public var end: Date
    public var desc: String?

    public init(channelID: String, title: String, start: Date, end: Date, desc: String? = nil) {
        self.channelID = channelID
        self.title = title
        self.start = start
        self.end = end
        self.desc = desc
    }
}

public enum EPGParser {
    /// 自动识别 XMLTV / JSON
    public static func parse(_ text: String, fallbackChannelID: String = "") -> [EPGProgram] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") {
            return parseXMLTV(trimmed, fallbackChannelID: fallbackChannelID)
        }
        return parseJSON(trimmed, fallbackChannelID: fallbackChannelID)
    }

    /// 轻量 JSON：`[{"title","start","end","channel"?,"desc"?}]`，时间支持 ISO8601 或 Unix 秒
    public static func parseJSON(_ text: String, fallbackChannelID: String = "") -> [EPGProgram] {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return array.compactMap { obj in
            guard let title = obj["title"] as? String, !title.isEmpty else { return nil }
            guard let start = parseDate(obj["start"]),
                  let end = parseDate(obj["end"]), end > start else { return nil }
            let channel = (obj["channel"] as? String) ?? (obj["channel_id"] as? String) ?? fallbackChannelID
            return EPGProgram(channelID: channel, title: title, start: start, end: end,
                              desc: obj["desc"] as? String)
        }
        .sorted { $0.start < $1.start }
    }

    /// XMLTV：`<programme start="..." stop="..." channel="..."><title>…</title></programme>`
    public static func parseXMLTV(_ text: String, fallbackChannelID: String = "") -> [EPGProgram] {
        guard let data = text.data(using: .utf8) else { return [] }
        let delegate = XMLTVDelegate(fallbackChannelID: fallbackChannelID)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.programs.sorted { $0.start < $1.start }
    }

    /// 当前与下一档节目
    public static func currentAndNext(_ programs: [EPGProgram], channelID: String? = nil,
                                      at now: Date = Date()) -> (current: EPGProgram?, next: EPGProgram?) {
        let list = programs.filter { channelID == nil || $0.channelID == channelID }
            .sorted { $0.start < $1.start }
        let current = list.last { $0.start <= now && $0.end > now }
        let next = list.first { $0.start > now }
        return (current, next)
    }

    static func parseDate(_ raw: Any?) -> Date? {
        if let number = raw as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        guard let string = raw as? String else { return nil }
        // Apple Foundation 的 ISO8601DateFormatter 带 .withFractionalSeconds 时要求必须存在小数秒，
        // 因此分别尝试标准格式与带小数秒格式，兼容 "2026-12-27T00:00:00Z" 与 "...00.123Z"。
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: string) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let formats = ["yyyyMMddHHmmss Z", "yyyyMMddHHmmssZ", "yyyyMMddHHmmss", "yyyy-MM-dd HH:mm:ss"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.dateFormat = format
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    private final class XMLTVDelegate: NSObject, XMLParserDelegate {
        let fallbackChannelID: String
        var programs: [EPGProgram] = []
        private var current: (channel: String, start: String, stop: String, title: String, desc: String)?
        private var element = ""

        init(fallbackChannelID: String) { self.fallbackChannelID = fallbackChannelID }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            element = elementName
            if elementName == "programme" {
                current = (
                    attributeDict["channel"] ?? fallbackChannelID,
                    attributeDict["start"] ?? "",
                    attributeDict["stop"] ?? attributeDict["end"] ?? "",
                    "", ""
                )
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard current != nil else { return }
            if element == "title" { current?.title += string }
            else if element == "desc" { current?.desc += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "programme", let item = current {
                if let start = parseDate(item.start),
                   let end = parseDate(item.stop), end > start,
                   !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    programs.append(EPGProgram(
                        channelID: item.channel,
                        title: item.title.trimmingCharacters(in: .whitespacesAndNewlines),
                        start: start, end: end,
                        desc: item.desc.isEmpty ? nil : item.desc.trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                }
                current = nil
            }
            element = ""
        }
    }
}
