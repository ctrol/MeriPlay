import Foundation
import CZlib

/// 受限 ZIP 读取错误（GuoApp 模块 zip 导入）。
public enum ZipArchiveError: LocalizedError, Equatable {
    case tooLarge
    case invalidSignature
    case corruptedEntry(String)
    case unsupportedZIP64
    case unsupportedCompression(Int32)
    case unsafePath(String)
    case tooManyEntries
    case missingManifest
    case inflateFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "zip 包或解压内容超出上限（压缩包 8MB / 单文件 4MB）"
        case .invalidSignature: return "不是有效的 zip 文件（缺少 ZIP 头或中央目录）"
        case .corruptedEntry(let path): return "zip 条目损坏：\(path)"
        case .unsupportedZIP64: return "暂不支持 ZIP64 格式，请重新打包为普通 zip"
        case .unsupportedCompression(let method): return "不支持的 zip 压缩方式：\(method)（仅支持 stored / deflate）"
        case .unsafePath(let path): return "zip 包含不安全路径：\(path)"
        case .tooManyEntries: return "zip 条目数量超过上限"
        case .missingManifest: return "zip 中未找到 manifest.json（模块清单）"
        case .inflateFailed(let code): return "zip 解压失败（zlib 错误 \(code)）"
        }
    }
}

/// 从 GuoApp 模块 zip 中解出的两份文件。
public struct GuoAppZipModule: Sendable {
    public let manifest: Data
    public let mainJS: Data?
    public let manifestPath: String
    public let mainJSPath: String?

    public init(manifest: Data, mainJS: Data?, manifestPath: String, mainJSPath: String?) {
        self.manifest = manifest
        self.mainJS = mainJS
        self.manifestPath = manifestPath
        self.mainJSPath = mainJSPath
    }
}

/// 只读 ZIP 解压器：仅在内存中提取模块文件，不落盘、不执行脚本。
/// 用于 GuoApp zip 上传导入；对条目数、压缩与解压体积、路径穿越做硬限制。
public enum ZipArchiveReader {
    public static let maxArchiveBytes = 8 * 1024 * 1024
    public static let maxEntryBytes = 4 * 1024 * 1024
    public static let maxEntries = 256

    private struct Entry {
        let path: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    /// 识别 zip 魔数（普通 zip / 空 zip / 跨盘标记）。
    public static func isZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b = [UInt8](data.prefix(4))
        return b[0] == 0x50 && b[1] == 0x4B &&
            ((b[2] == 0x03 && b[3] == 0x04) ||
             (b[2] == 0x05 && b[3] == 0x06) ||
             (b[2] == 0x07 && b[3] == 0x08))
    }

    /// 提取 GuoApp 模块：`manifest.json` 优先取路径最浅者，`main.js` 优先取与 manifest 同目录者。
    /// 兼容 `manifest.json + main.js` 平铺与 `模块目录/manifest.json + 模块目录/main.js` 两种打包方式。
    public static func extractGuoAppModule(from data: Data) throws -> GuoAppZipModule {
        try extractModule(from: data, manifestNames: ["manifest.json"])
    }

    /// 提取 BT 模块：标准包 `manifest.json`，兼容旧名 `bt-manifest.json`。
    /// main.js 若存在会一并返回，由安装器拒绝（BT 模块不执行脚本）。
    public static func extractBTModule(from data: Data) throws -> GuoAppZipModule {
        try extractModule(from: data, manifestNames: ["manifest.json", "bt-manifest.json"])
    }

    static func extractModule(from data: Data, manifestNames: [String]) throws -> GuoAppZipModule {
        let entries = try readCentralDirectory(data)
        let manifests = entries.filter { manifestNames.contains(basename(of: $0.path).lowercased()) }
        guard let manifestEntry = manifests.min(by: { depth(of: $0.path) < depth(of: $1.path) }) else {
            throw ZipArchiveError.missingManifest
        }
        let bytes = [UInt8](data)
        let manifestData = try readEntry(manifestEntry, from: bytes)
        guard let manifestText = String(data: manifestData, encoding: .utf8),
              !manifestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZipArchiveError.corruptedEntry(manifestEntry.path)
        }

        let scripts = entries.filter { basename(of: $0.path).lowercased() == "main.js" }
        let manifestDir = directory(of: manifestEntry.path)
        let jsEntry = scripts.first { directory(of: $0.path) == manifestDir }
            ?? scripts.min(by: { depth(of: $0.path) < depth(of: $1.path) })
        let jsData = try jsEntry.map { try readEntry($0, from: bytes) }

        return GuoAppZipModule(
            manifest: manifestData,
            mainJS: jsData,
            manifestPath: manifestEntry.path,
            mainJSPath: jsEntry?.path
        )
    }

    // MARK: - 解析

    private static func readCentralDirectory(_ data: Data) throws -> [Entry] {
        guard data.count <= maxArchiveBytes else { throw ZipArchiveError.tooLarge }
        guard isZip(data) else { throw ZipArchiveError.invalidSignature }
        let bytes = [UInt8](data)

        // 自尾部回溯定位 EOCD（0x06054b50），注释最长 65535 字节
        let minPos = max(0, bytes.count - 22 - 65_535)
        var eocd = -1
        var fallback = -1
        if bytes.count >= 22 {
            for i in stride(from: bytes.count - 22, through: minPos, by: -1) {
                guard bytes[i] == 0x50, bytes[i + 1] == 0x4B,
                      bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 else { continue }
                if fallback < 0 { fallback = i }
                let commentLen = Int(try u16(bytes, i + 20))
                if i + 22 + commentLen == bytes.count {
                    eocd = i
                    break
                }
            }
        }
        guard eocd >= 0 || fallback >= 0 else { throw ZipArchiveError.invalidSignature }
        let end = eocd >= 0 ? eocd : fallback

        let totalEntries = Int(try u16(bytes, end + 10))
        let cdSize = Int(try u32(bytes, end + 12))
        let cdOffset = Int(try u32(bytes, end + 16))
        if totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw ZipArchiveError.unsupportedZIP64
        }
        guard totalEntries <= maxEntries else { throw ZipArchiveError.tooManyEntries }
        guard totalEntries > 0 else { throw ZipArchiveError.missingManifest }
        let cdEnd = cdOffset + cdSize
        guard cdOffset >= 0, cdSize >= 0, cdEnd <= bytes.count else {
            throw ZipArchiveError.corruptedEntry("中央目录")
        }

        var entries: [Entry] = []
        entries.reserveCapacity(totalEntries)
        var pos = cdOffset
        for _ in 0..<totalEntries {
            guard pos + 46 <= cdEnd else { throw ZipArchiveError.invalidSignature }
            guard try u32(bytes, pos) == 0x0201_4B50 else {
                throw ZipArchiveError.invalidSignature
            }
            let method = try u16(bytes, pos + 10)
            let compressedSize = Int(try u32(bytes, pos + 20))
            let uncompressedSize = Int(try u32(bytes, pos + 24))
            let nameLen = Int(try u16(bytes, pos + 28))
            let extraLen = Int(try u16(bytes, pos + 30))
            let commentLen = Int(try u16(bytes, pos + 32))
            let localOffset = Int(try u32(bytes, pos + 42))
            let nameStart = pos + 46
            guard nameStart + nameLen + extraLen + commentLen <= cdEnd else {
                throw ZipArchiveError.corruptedEntry("中央目录条目")
            }
            let path = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            pos = nameStart + nameLen + extraLen + commentLen

            if path.hasSuffix("/") { continue } // 目录项
            guard isSafePath(path) else { throw ZipArchiveError.unsafePath(path) }
            guard compressedSize <= maxArchiveBytes, uncompressedSize <= maxEntryBytes else {
                throw ZipArchiveError.tooLarge
            }
            entries.append(Entry(
                path: path,
                method: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localOffset: localOffset
            ))
        }
        return entries
    }

    private static func readEntry(_ entry: Entry, from bytes: [UInt8]) throws -> Data {
        let off = entry.localOffset
        guard off >= 0, off + 30 <= bytes.count else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }
        guard try u32(bytes, off) == 0x0403_4B50 else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }
        let nameLen = Int(try u16(bytes, off + 26))
        let extraLen = Int(try u16(bytes, off + 28))
        let start = off + 30 + nameLen + extraLen
        guard start >= 0, start + entry.compressedSize <= bytes.count else {
            throw ZipArchiveError.corruptedEntry(entry.path)
        }
        let compressed = Array(bytes[start..<(start + entry.compressedSize)])
        switch entry.method {
        case 0: // stored
            guard compressed.count == entry.uncompressedSize else {
                throw ZipArchiveError.corruptedEntry(entry.path)
            }
            return Data(compressed)
        case 8: // deflate
            let expanded = try inflateRaw(compressed, expected: entry.uncompressedSize)
            guard expanded.count == entry.uncompressedSize else {
                throw ZipArchiveError.corruptedEntry(entry.path)
            }
            return expanded
        default:
            throw ZipArchiveError.unsupportedCompression(Int32(entry.method))
        }
    }

    /// 原始 deflate 解压（zlib -MAX_WBITS，无 zlib/gzip 外壳）。
    private static func inflateRaw(_ input: [UInt8], expected: Int) throws -> Data {
        guard expected <= maxEntryBytes, !input.isEmpty else { throw ZipArchiveError.tooLarge }
        var stream = z_stream()
        stream.zalloc = nil
        stream.zfree = nil
        stream.opaque = nil
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ZipArchiveError.inflateFailed(-1)
        }
        defer { _ = inflateEnd(&stream) }

        let chunk = 16 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunk)
        var output = Data()
        output.reserveCapacity(expected)

        try input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                throw ZipArchiveError.corruptedEntry("deflate 输入")
            }
            try outBuffer.withUnsafeMutableBytes { rawOut in
                guard let outBase = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                    throw ZipArchiveError.corruptedEntry("deflate 输出")
                }
                var inOffset = 0
                while true {
                    stream.next_in = UnsafeMutablePointer(mutating: inBase + inOffset)
                    stream.avail_in = uInt(input.count - inOffset)
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunk)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunk - Int(stream.avail_out)
                    guard output.count + produced <= maxEntryBytes else {
                        throw ZipArchiveError.tooLarge
                    }
                    output.append(outBase, count: produced)
                    inOffset = input.count - Int(stream.avail_in)
                    if status == Z_STREAM_END { return }
                    guard status == Z_OK else { throw ZipArchiveError.inflateFailed(status) }
                    if produced == 0 && stream.avail_in == 0 {
                        throw ZipArchiveError.corruptedEntry("deflate 流提前结束")
                    }
                }
            }
        }
        return output
    }

    // MARK: - 工具

    private static func u16(_ bytes: [UInt8], _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else {
            throw ZipArchiveError.corruptedEntry("头截断")
        }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else {
            throw ZipArchiveError.corruptedEntry("头截断")
        }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func isSafePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        return !path.split(separator: "/").contains { String($0) == ".." }
    }

    private static func basename(of path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private static func directory(of path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count > 1 ? parts.dropLast().joined(separator: "/") : ""
    }

    private static func depth(of path: String) -> Int {
        path.split(separator: "/").count
    }
}
