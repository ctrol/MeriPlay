import XCTest
@testable import MeriCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// 本地流服务测试（M2-3）：HTTP Range 解析与 byte-range 响应，全离线可跑。
final class POSIXStreamServerTests: XCTestCase {

    private final class Fixture {
        let server = POSIXStreamServer()
        let data: Data
        let size: Int

        init(size: Int) {
            self.size = size
            data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
            try? server.start()
        }

        func register(taskID: String, stall: Bool = false) -> URL {
            server.registerStream(
                taskID: taskID, fileID: 0, totalSize: Int64(data.count),
                readyRun: { [data, size] offset, want in
                    if stall && offset > Int64(size) / 2 { return 0 }   // 后半永远未就绪
                    return want
                },
                reader: { [data] offset, length in
                    let start = data.index(data.startIndex, offsetBy: Int(offset))
                    let end = data.index(start, offsetBy: Int(length))
                    return data.subdata(in: start..<end)
                }
            )
        }
    }

    // MARK: - Range 解析

    func testParseRange() throws {
        let server = POSIXStreamServer()
        guard case .full = server.parseRange(nil, total: 100) else {
            return XCTFail("无 Range 应为 full")
        }
        guard case .bytes(10, 20) = server.parseRange("bytes=10-20", total: 100) else {
            return XCTFail("bytes=10-20")
        }
        guard case .bytes(50, 99) = server.parseRange("bytes=50-", total: 100) else {
            return XCTFail("bytes=50- 应 clamp 到 total-1")
        }
        guard case .bytes(90, 99) = server.parseRange("bytes=-10", total: 100) else {
            return XCTFail("suffix -10")
        }
        guard case .bytes(0, 99) = server.parseRange("bytes=-5000", total: 100) else {
            return XCTFail("suffix 超界 clamp")
        }
        guard case .invalid = server.parseRange("bytes=200-300", total: 100) else {
            return XCTFail("start 超界应 invalid")
        }
        guard case .bytes(10, 99) = server.parseRange("bytes=10-500", total: 100) else {
            return XCTFail("end 超界 clamp")
        }
    }

    private func asBytes(_ range: POSIXStreamServer.ParsedRange) -> (Int64, Int64)? {
        if case .bytes(let a, let b) = range { return (a, b) }
        return nil
    }

    // MARK: - 真实 HTTP 往返

    func testRangeRequest206() throws {
        let fixture = Fixture(size: 1000)
        let url = fixture.register(taskID: "t206")
        let response = try httpRequest(url: url, range: "bytes=100-199")
        XCTAssertTrue(response.status.hasPrefix("206"), "应返回 206，实际 \(response.status)")
        XCTAssertEqual(response.headers["content-range"], "bytes 100-199/1000")
        XCTAssertEqual(response.headers["content-length"], "100")
        XCTAssertEqual(response.body.count, 100)
        XCTAssertEqual(response.body.first, fixture.data[100])
        XCTAssertEqual(response.body.last, fixture.data[199])
    }

    func testFullRequest200() throws {
        let fixture = Fixture(size: 512)
        let url = fixture.register(taskID: "t200")
        let response = try httpRequest(url: url, range: nil)
        XCTAssertTrue(response.status.hasPrefix("200"))
        XCTAssertEqual(response.body.count, 512)
    }

    func testSuffixRange() throws {
        let fixture = Fixture(size: 1000)
        let url = fixture.register(taskID: "tsuf")
        let response = try httpRequest(url: url, range: "bytes=-100")
        XCTAssertTrue(response.status.hasPrefix("206"))
        XCTAssertEqual(response.headers["content-range"], "bytes 900-999/1000")
        XCTAssertEqual(response.body.count, 100)
    }

    func testOutOfRange416() throws {
        let fixture = Fixture(size: 1000)
        let url = fixture.register(taskID: "t416")
        let response = try httpRequest(url: url, range: "bytes=2000-3000")
        XCTAssertTrue(response.status.hasPrefix("416"), "超界应 416，实际 \(response.status)")
    }

    func testStallTimeoutDisconnects() throws {
        let fixture = Fixture(size: 1000)
        fixture.server.stallTimeout = 1   // 加速测试
        let url = fixture.register(taskID: "tstall", stall: true)
        // 请求 [800-900)（stall 模拟中该区间永不就绪）→ 超时后连接断开，无完整 body
        XCTAssertThrowsError(try httpRequest(url: url, range: "bytes=800-900", timeout: 5))
    }

    func testUnregisteredStream404() throws {
        let fixture = Fixture(size: 100)
        _ = fixture.register(taskID: "known")
        let url = URL(string: "http://127.0.0.1:\(fixture.server.listeningPort)/stream/unknown/0")!
        let response = try httpRequest(url: url, range: nil)
        XCTAssertTrue(response.status.hasPrefix("404"))
    }

    // MARK: - 最小 POSIX HTTP 客户端（测试专用）

    private struct RawResponse {
        let status: String
        let headers: [String: String]
        let body: Data
    }

    private func httpRequest(url: URL, range: String?, timeout: Int32 = 5) throws -> RawResponse {
        guard let host = url.host, let port = url.port else {
            throw URLError(.badURL)
        }
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw POSIXStreamServer.ServerError.socketFailed("socket") }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian

        let connectResult = withUnsafePointer(to: addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connectResult == 0 else { throw URLError(.cannotConnectToHost) }

        var request = "GET \(url.path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
        if let range {
            request += "Range: \(range)\r\n"
        }
        request += "\r\n"
        var sent = 0
        let bytes = [UInt8](request.utf8)
        while sent < bytes.count {
            let n = bytes.withUnsafeBufferPointer { buf in
                send(fd, buf.baseAddress! + sent, bytes.count - sent, 0)
            }
            guard n > 0 else { throw URLError(.networkConnectionLost) }
            sent += n
        }

        // 读响应（Connection: close → 读到 EOF）
        var body = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            body.append(contentsOf: chunk[0..<n])
        }
        guard !body.isEmpty else { throw URLError(.badServerResponse) }

        let text = String(decoding: body, as: UTF8.self)
        guard let headEnd = text.range(of: "\r\n\r\n") else {
            throw URLError(.badServerResponse)
        }
        let head = String(text[..<headEnd.lowerBound])
        let responseBody = body.dropFirst(head.utf8.count + 4)

        let lines = head.components(separatedBy: "\r\n")
        let status = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2 {
                headers[kv[0].trimmingCharacters(in: .whitespaces).lowercased()] =
                    kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        // 服务端可能已写入部分头 + 断开（stall 场景）→ body 长度不足时抛错
        if let contentLength = headers["content-length"].flatMap(Int.init),
           Int(responseBody.count) < contentLength {
            throw URLError(.networkConnectionLost)
        }
        return RawResponse(status: status, headers: headers, body: Data(responseBody))
    }
}
