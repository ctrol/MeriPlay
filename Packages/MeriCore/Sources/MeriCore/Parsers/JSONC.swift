import Foundation

/// JSONC 容错：逐字符剔除 `//` 行注释与块注释，跳过字符串字面量。
/// 实测订阅源 `http://xhztv.top/xhz` 头部即含 `//` 注释，需此预处理。
public enum JSONC {
    public static func stripComments(from input: String) -> String {
        var out = [Character]()
        out.reserveCapacity(input.count)
        var iterator = input.makeIterator()
        var pending: Character? = nil
        var inString = false

        func next() -> Character? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }

        while let ch = next() {
            if inString {
                out.append(ch)
                if ch == "\\" {
                    if let esc = next() { out.append(esc) }
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }
            if ch == "\"" {
                inString = true
                out.append(ch)
                continue
            }
            if ch == "/" {
                guard let n = next() else { out.append(ch); break }
                if n == "/" {
                    // 行注释：吞到行尾
                    while let c = next(), c != "\n" {}
                    out.append("\n")
                } else if n == "*" {
                    // 块注释：吞到 */
                    var prev: Character? = nil
                    loop: while let c = next() {
                        if prev == "*" && c == "/" { break loop }
                        prev = c
                    }
                } else {
                    out.append(ch)
                    pending = n
                }
                continue
            }
            out.append(ch)
        }
        return String(out)
    }

    /// 解析 JSONC 文本为 [String: Any]
    public static func parseObject(_ text: String) throws -> [String: Any] {
        let cleaned = stripComments(from: text)
        guard let data = cleaned.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.invalidJSON("顶层不是 JSON 对象")
        }
        return obj
    }

    public enum ParseError: Error, LocalizedError {
        case invalidJSON(String)
        public var errorDescription: String? {
            switch self {
            case .invalidJSON(let reason): return "解析失败：\(reason)"
            }
        }
    }
}
