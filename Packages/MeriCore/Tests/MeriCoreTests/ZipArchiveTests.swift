import XCTest
import CZlib
@testable import MeriCore

/// GuoApp zip 上传导入：ZIP 解析、stored/deflate 解压与安全边界。
final class ZipArchiveTests: XCTestCase {
    private struct Spec {
        let path: String
        let body: Data
        let deflate: Bool
    }

    private let manifest = Data(#"{"id":"demo.z","name":"示例模块","version":"1.0.0","api":2,"hosts":["example.com"]}"#.utf8)
    private let mainJS = Data("exports.search = function(k){ return {list: []}; };".utf8)

    func testStoredZipExtractsModule() throws {
        let zip = try buildZip([
            Spec(path: "manifest.json", body: manifest, deflate: false),
            Spec(path: "main.js", body: mainJS, deflate: false)
        ])
        XCTAssertTrue(ZipArchiveReader.isZip(zip))
        let module = try ZipArchiveReader.extractGuoAppModule(from: zip)
        XCTAssertEqual(module.manifest, manifest)
        XCTAssertEqual(module.mainJS, mainJS)
        XCTAssertEqual(module.manifestPath, "manifest.json")
        XCTAssertEqual(module.mainJSPath, "main.js")
    }

    func testDeflateZipInDirectoryExtractsModule() throws {
        let zip = try buildZip([
            Spec(path: "demo/", body: Data(), deflate: false),
            Spec(path: "demo/manifest.json", body: manifest, deflate: true),
            Spec(path: "demo/main.js", body: mainJS, deflate: true)
        ])
        let module = try ZipArchiveReader.extractGuoAppModule(from: zip)
        XCTAssertEqual(module.manifest, manifest)
        XCTAssertEqual(module.mainJS, mainJS)
        XCTAssertEqual(module.manifestPath, "demo/manifest.json")
        XCTAssertEqual(module.mainJSPath, "demo/main.js")
    }

    func testPrefersMainJSNextToManifest() throws {
        let otherJS = Data("exports.search = function(){ return {list: []}; };".utf8)
        let zip = try buildZip([
            Spec(path: "main.js", body: otherJS, deflate: false),
            Spec(path: "sub/manifest.json", body: manifest, deflate: false),
            Spec(path: "sub/main.js", body: mainJS, deflate: false)
        ])
        let module = try ZipArchiveReader.extractGuoAppModule(from: zip)
        XCTAssertEqual(module.mainJSPath, "sub/main.js")
        XCTAssertEqual(module.mainJS, mainJS)
    }

    func testPureConfigZipWithoutMainJS() throws {
        let zip = try buildZip([Spec(path: "manifest.json", body: manifest, deflate: true)])
        let module = try ZipArchiveReader.extractGuoAppModule(from: zip)
        XCTAssertEqual(module.manifest, manifest)
        XCTAssertNil(module.mainJS)
        XCTAssertNil(module.mainJSPath)
    }

    func testRejectsMissingManifestAndUnsafePath() throws {
        let noManifest = try buildZip([Spec(path: "main.js", body: mainJS, deflate: false)])
        XCTAssertThrowsError(try ZipArchiveReader.extractGuoAppModule(from: noManifest)) { error in
            XCTAssertEqual(error as? ZipArchiveError, .missingManifest)
        }

        let traversal = try buildZip([
            Spec(path: "../manifest.json", body: manifest, deflate: false)
        ])
        XCTAssertThrowsError(try ZipArchiveReader.extractGuoAppModule(from: traversal)) { error in
            XCTAssertEqual(error as? ZipArchiveError, .unsafePath("../manifest.json"))
        }

        let absolute = try buildZip([
            Spec(path: "/manifest.json", body: manifest, deflate: false)
        ])
        XCTAssertThrowsError(try ZipArchiveReader.extractGuoAppModule(from: absolute)) { error in
            XCTAssertEqual(error as? ZipArchiveError, .unsafePath("/manifest.json"))
        }
    }

    func testRejectsNonZipAndOversized() throws {
        XCTAssertFalse(ZipArchiveReader.isZip(Data("not a zip".utf8)))
        XCTAssertThrowsError(try ZipArchiveReader.extractGuoAppModule(from: Data("not a zip".utf8))) { error in
            XCTAssertEqual(error as? ZipArchiveError, .invalidSignature)
        }
        let big = Data(repeating: 0x41, count: ZipArchiveReader.maxArchiveBytes + 1)
        XCTAssertThrowsError(try ZipArchiveReader.extractGuoAppModule(from: big)) { error in
            XCTAssertEqual(error as? ZipArchiveError, .tooLarge)
        }
    }

    // MARK: - 构造测试 zip（不依赖外部命令）

    private func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xff), UInt8(value >> 8)])
    }

    private func le32(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
            UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)
        ])
    }

    private func deflateRaw(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8,
                            Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            XCTFail("deflateInit2_ 失败")
            return Data()
        }
        defer { _ = deflateEnd(&stream) }
        let outCapacity = data.count + 1024
        var out = [UInt8](repeating: 0, count: outCapacity)
        return data.withUnsafeBytes { rawIn in
            out.withUnsafeMutableBytes { rawOut in
                stream.next_in = UnsafeMutablePointer(mutating: rawIn.baseAddress!.assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(data.count)
                stream.next_out = rawOut.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(outCapacity)
                let status = deflate(&stream, Z_FINISH)
                XCTAssertEqual(status, Z_STREAM_END)
                let count = outCapacity - Int(stream.avail_out)
                let base = rawOut.baseAddress!.assumingMemoryBound(to: UInt8.self)
                return Data(UnsafeBufferPointer(start: base, count: count))
            }
        }
    }

    private func buildZip(_ specs: [Spec]) throws -> Data {
        var local = Data()
        var central = Data()
        for spec in specs {
            let name = Array(spec.path.utf8)
            let compressed = spec.deflate ? try deflateRaw(spec.body) : spec.body
            let method: UInt16 = spec.deflate ? 8 : 0
            let rawBody = [UInt8](spec.body)
            let crc = rawBody.withUnsafeBytes { buf in
                crc32(0, buf.baseAddress?.assumingMemoryBound(to: Bytef.self), uInt(rawBody.count))
            }
            let offset = local.count

            local.append(le32(0x0403_4B50))
            local.append(le16(20))
            local.append(le16(0))
            local.append(le16(method))
            local.append(le16(0))
            local.append(le16(0))
            local.append(le32(UInt32(crc)))
            local.append(le32(UInt32(compressed.count)))
            local.append(le32(UInt32(spec.body.count)))
            local.append(le16(UInt16(name.count)))
            local.append(le16(0))
            local.append(contentsOf: name)
            local.append(compressed)

            central.append(le32(0x0201_4B50))
            central.append(le16(20))
            central.append(le16(20))
            central.append(le16(0))
            central.append(le16(method))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le32(UInt32(crc)))
            central.append(le32(UInt32(compressed.count)))
            central.append(le32(UInt32(spec.body.count)))
            central.append(le16(UInt16(name.count)))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le32(0))
            central.append(le32(UInt32(offset)))
            central.append(contentsOf: name)
        }

        var eocd = Data()
        eocd.append(le32(0x0605_4B50))
        eocd.append(le16(0))
        eocd.append(le16(0))
        eocd.append(le16(UInt16(specs.count)))
        eocd.append(le16(UInt16(specs.count)))
        eocd.append(le32(UInt32(central.count)))
        eocd.append(le32(UInt32(local.count)))
        eocd.append(le16(0))
        return local + central + eocd
    }
}
