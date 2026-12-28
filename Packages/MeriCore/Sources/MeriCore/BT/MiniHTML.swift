import Foundation

// MARK: - 迷你 HTML 解析器（BtRuleParser v1，T-05）

/// 与 `FongMiSpiderShim` 同语义的 Swift 实现（BT 模块为声明式规则，无脚本，
/// 选择器在 Swift 编译期执行；不引入 GPL drpy2）。
///
/// 支持：tag / `.class` / `#id` / `tag.cls#id` / `[attr]` / `[attr=v]` / `*`，
/// 链式 `&&` 分段；末段 `Text` / `Html` / `@attr` / 裸属性名。
public enum MiniHTML {

    public final class Node {
        public var tag: String
        public var attrs: [String: String]
        public var children: [Node]
        public var text: String
        public weak var parent: Node?

        init(tag: String, attrs: [String: String] = [:], parent: Node? = nil) {
            self.tag = tag
            self.attrs = attrs
            self.children = []
            self.text = ""
            self.parent = parent
        }

        var classes: [String] {
            (attrs["class"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        }
        var isElement: Bool { tag != "#text" && tag != "root" }
    }

    // MARK: 解析

    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]
    static let rawTextElements: Set<String> = ["script", "style"]

    /// 解析 HTML 文档为节点树（root.tag == "root"）。
    /// 注释 / CDATA 剔除；script/style 原文内容作为纯文本（直扫闭合标签，不做标签解析）；
    /// void 元素不产生子栈；闭合标签弹栈至同名开节点（含自身）。
    public static func parse(_ html: String) -> Node {
        let root = Node(tag: "root")
        var stack: [Node] = [root]
        var cleaned = html
        cleaned = cleaned.replacingOccurrences(
            of: "<!--[\\s\\S]*?-->", with: "", options: [.regularExpression, .caseInsensitive])
        cleaned = cleaned.replacingOccurrences(
            of: "<!\\[CDATA\\[[\\s\\S]*?\\]\\]>", with: "", options: [.regularExpression, .caseInsensitive])
        let ns = cleaned as NSString
        let length = ns.length

        func appendText(_ text: String) {
            let decoded = decodeEntities(text)
            guard !decoded.isEmpty else { return }
            if let last = stack.last?.children.last, last.tag == "#text" {
                last.text += decoded
            } else {
                let node = Node(tag: "#text", parent: stack.last)
                node.text = decoded
                stack.last?.children.append(node)
            }
        }

        let tagRe = try! NSRegularExpression(
            pattern: "<(/?)([a-zA-Z][a-zA-Z0-9:-]*)((?:[^>\"']|\"[^\"]*\"|'[^']*')*)(/?)>", options: [])
        let attrRe = try! NSRegularExpression(
            pattern: "([a-zA-Z_:][-a-zA-Z0-9_:.]*)\\s*(?:=\\s*(\"[^\"]*\"|'[^']*'|[^\\s\"'>]+))?", options: [])
        var rawUntil: String? = nil
        var pos = 0

        while pos < length {
            // script/style 原文模式：直扫闭合标签，内容整体作为文本
            if let until = rawUntil {
                let closeRe = try! NSRegularExpression(
                    pattern: "</\\s*\(NSRegularExpression.escapedPattern(for: until))\\s*>",
                    options: [.caseInsensitive])
                let restRange = NSRange(location: pos, length: length - pos)
                if let m = closeRe.firstMatch(in: cleaned, options: [], range: restRange) {
                    appendText(ns.substring(with: NSRange(location: pos, length: m.range.location - pos)))
                    if stack.last?.tag == until { stack.removeLast() }
                    pos = NSMaxRange(m.range)
                } else {
                    appendText(ns.substring(with: restRange))
                    if stack.last?.tag == until { stack.removeLast() }
                    pos = length
                }
                rawUntil = nil
                continue
            }

            let restRange = NSRange(location: pos, length: length - pos)
            guard let m = tagRe.firstMatch(in: cleaned, options: [], range: restRange) else {
                appendText(ns.substring(with: restRange))
                break
            }
            if m.range.location > pos {
                appendText(ns.substring(with: NSRange(location: pos, length: m.range.location - pos)))
            }
            pos = NSMaxRange(m.range)

            let closing = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ""
            let name = ns.substring(with: m.range(at: 2)).lowercased()
            let attrChunk = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : ""
            let selfClosed = m.range(at: 4).location != NSNotFound && !ns.substring(with: m.range(at: 4)).isEmpty

            if !closing.isEmpty {
                // 闭合标签：回溯最近同名开节点并弹栈（含自身）
                if let index = stack.lastIndex(where: { $0.tag == name && $0.isElement }) {
                    stack.removeSubrange(index...)
                }
                continue
            }

            var attrs: [String: String] = [:]
            attrRe.enumerateMatches(in: attrChunk, options: [],
                                    range: NSRange(attrChunk.startIndex..., in: attrChunk)) { am, _, _ in
                guard let am, let keyRange = Range(am.range(at: 1), in: attrChunk) else { return }
                let key = attrChunk[keyRange].lowercased()
                var value = ""
                if am.range(at: 2).location != NSNotFound,
                   let valueRange = Range(am.range(at: 2), in: attrChunk) {
                    value = String(attrChunk[valueRange])
                    if value.hasPrefix("\"") || value.hasPrefix("'") {
                        value = String(value.dropFirst().dropLast())
                    }
                }
                attrs[key] = decodeEntities(value)
            }

            let node = Node(tag: name, attrs: attrs, parent: stack.last)
            stack.last?.children.append(node)
            if !selfClosed && !voidElements.contains(name) {
                stack.append(node)
                if rawTextElements.contains(name) { rawUntil = name }
            }
        }
        return root
    }

    static let entityMap: [String: String] = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
        "&apos;": "'", "&#39;": "'", "&nbsp;": " ", "&#x27;": "'"
    ]

    public static func decodeEntities(_ text: String) -> String {
        var out = text
        for (entity, char) in entityMap {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        // 数字实体 &#123; / &#x1F;（经 NSRegularExpression 逐个替换）
        let decRe = try! NSRegularExpression(pattern: "&#(\\d+);")
        let hexRe = try! NSRegularExpression(pattern: "&#x([0-9a-fA-F]+);")
        func replace(_ re: NSRegularExpression, transform: (String) -> String) -> String {
            var result = ""
            var cursor = out.startIndex
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)) {
                guard let full = Range(m.range, in: out),
                      let group = Range(m.range(at: 1), in: out) else { continue }
                result += out[cursor..<full.lowerBound]
                result += transform(String(out[group]))
                cursor = full.upperBound
            }
            result += out[cursor...]
            return result
        }
        out = replace(hexRe) { hex in
            String(UnicodeScalar(UInt32(hex, radix: 16) ?? 32) ?? " ")
        }
        out = replace(decRe) { dec in
            String(UnicodeScalar(UInt32(dec) ?? 32) ?? " ")
        }
        return out
    }

    // MARK: 遍历与选择器

    /// 深度优先所有后代元素。
    public static func descendants(_ node: Node) -> [Node] {
        var out: [Node] = []
        for child in node.children {
            if child.isElement { out.append(child) }
            out.append(contentsOf: descendants(child))
        }
        return out
    }

    /// 选择器链：`body&&.list&&.item`；返回按首段匹配后逐段下钻的全部节点。
    public static func select(_ root: Node, _ chain: String) -> [Node] {
        let segments = chain.components(separatedBy: "&&").map { $0.trimmingCharacters(in: CharacterSet.whitespaces) }
        guard !segments.isEmpty, !segments[0].isEmpty else { return [] }
        // 首段同样要匹配：从行节点出发时在后代中找（行自身命中也算，
        // 如 select(row, ".result&&a.title")），不能直接把 root 当结果。
        var current: [Node] = (matchesUnit(root, segments[0]) ? [root] : [])
            + descendants(root).filter { matchesUnit($0, segments[0]) }
        for segment in segments.dropFirst() {
            guard !segment.isEmpty else { continue }
            var next: [Node] = []
            var seen = Set<ObjectIdentifier>()
            for node in current {
                for found in descendants(node).filter({ matchesUnit($0, segment) })
                where seen.insert(ObjectIdentifier(found)).inserted {
                    next.append(found)
                }
            }
            current = next
            if current.isEmpty { break }
        }
        return current
    }

    /// 单段匹配：`tag` / `.cls` / `#id` / `tag.cls#id` / `[attr]` / `[attr=v]` / `*`
    public static func matchesUnit(_ node: Node, _ unit: String) -> Bool {
        guard node.isElement else { return false }
        // 拆出属性谓词（可能多个）
        var remainder = unit
        var attrPredicates: [(String, String?)] = []
        while let open = remainder.firstIndex(of: "["),
              let close = remainder[open...].firstIndex(of: "]") {
            let inner = String(remainder[remainder.index(after: open)..<close])
            let parts = inner.components(separatedBy: "=")  // v1：无 maxSplits（[attr=v] 值不含 =）
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            attrPredicates.append((parts[0].lowercased(), parts.count > 1 ? parts[1] : nil))
            remainder.removeSubrange(open...close)
        }
        // 拆 tag / .cls / #id
        var tag: String? = nil
        var classes: [String] = []
        var ids: [String] = []
        var buffer = ""
        var mode: Character = "t"
        func flush() {
            guard !buffer.isEmpty else { return }
            switch mode {
            case "t": tag = buffer.lowercased()
            case ".": classes.append(buffer)
            case "#": ids.append(buffer)
            default: break
            }
            buffer = ""
        }
        for ch in remainder {
            if ch == "." || ch == "#" {
                flush()
                mode = ch
            } else {
                buffer.append(ch)
            }
        }
        flush()
        if let tag, tag != "*", node.tag != tag { return false }
        for cls in classes where !node.classes.contains(cls) { return false }
        for id in ids where node.attrs["id"] != id { return false }
        for (key, expected) in attrPredicates {
            guard let value = node.attrs[key] else { return false }
            if let expected, value != expected { return false }
        }
        return true
    }

    // MARK: 取值

    /// 递归文本内容
    public static func textOf(_ node: Node) -> String {
        var parts: [String] = []
        if node.tag == "#text" { parts.append(node.text) }
        for child in node.children {
            if child.tag == "#text" { parts.append(child.text) }
            else { parts.append(textOf(child)) }
        }
        return parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 节点外层 HTML（含自身标签）
    public static func outerOf(_ node: Node) -> String {
        if node.tag == "#text" { return node.text }
        let attrs = node.attrs.map { key, value in
            value.isEmpty ? " \(key)" : " \(key)=\"\(value)\""
        }.joined()
        let inner = node.children.map { child in
            child.tag == "#text" ? child.text : outerOf(child)
        }.joined()
        return "<\(node.tag)\(attrs)>\(inner)</\(node.tag)>"
    }

    public static func attr(_ node: Node, _ name: String) -> String? {
        node.attrs[name.lowercased()]
    }
}
