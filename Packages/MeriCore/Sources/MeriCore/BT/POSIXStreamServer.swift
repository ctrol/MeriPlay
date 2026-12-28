import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// 127.0.0.1 byte-range 流服务（T-03/P-02，M2-3）：
/// - POSIX socket + HTTP/1.1 Range 解析（bytes=start-end / start- / -suffix）
/// - 未就绪 piece 区间挂起等待（readyRun 驱动，分块流式发送，总等待有上限）
/// - 仅绑定回环地址；未就绪超时断开连接（播放器可重试）
public final class POSIXStreamServer: LocalStreamService, @unchecked Sendable {

    public private(set) var listeningPort: Int = 0

    /// 单个未就绪区间的最长等待（秒）；超时断开连接
    public var stallTimeout: TimeInterval = 30

    private struct Stream {
        let totalSize: Int64
        let readyRun: (Int64, Int64) -> Int64
        let reader: (Int64, Int64) -> Data?
    }

    private let lock = NSLock()
    private var streams: [String: Stream] = [:]   // key: taskID|fileID
    private var listenFD: Int32 = -1
    private var acceptThread: Thread?
    private var running = false

    public init() {}

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }

        #if canImport(Glibc)
        let sockType = Int32(SOCK_STREAM.rawValue)
        #else
        let sockType = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, sockType, 0)
        guard fd >= 0 else { throw ServerError.socketFailed(errnoText) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        #if !canImport(Glibc)
        signal(SIGPIPE, SIG_IGN)
        #endif

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0   // 随机可用端口
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian  // 仅回环
        let bindResult = withUnsafePointer(to: addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            throw ServerError.bindFailed(errnoText)
        }
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw ServerError.listenFailed(errnoText)
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else {
            close(fd)
            throw ServerError.bindFailed(errnoText)
        }

        listenFD = fd
        listeningPort = Int(UInt16(bigEndian: bound.sin_port))
        running = true

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "meriplay.stream-server"
        thread.start()
        acceptThread = thread
    }

    public func stop() {
        lock.lock()
        running = false
        if listenFD >= 0 {
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
            listenFD = -1
        }
        lock.unlock()
    }

    @discardableResult
    public func registerStream(taskID: String, fileID: Int, totalSize: Int64,
                               readyRun: @escaping (Int64, Int64) -> Int64,
                               reader: @escaping (Int64, Int64) -> Data?) -> URL {
        lock.lock()
        streams["\(taskID)|\(fileID)"] = Stream(
            totalSize: totalSize, readyRun: readyRun, reader: reader
        )
        lock.unlock()
        return URL(string: "http://127.0.0.1:\(listeningPort)/stream/\(sanitized(taskID))/\(fileID)")!
    }

    public func unregisterStream(taskID: String) {
        lock.lock()
        streams = streams.filter { !$0.key.hasPrefix("\(taskID)|") }
        lock.unlock()
    }

    // MARK: - 连接处理

    private func acceptLoop() {
        while true {
            lock.lock()
            let fd = listenFD
            let alive = running
            lock.unlock()
            guard alive, fd >= 0 else { return }

            let client = accept(fd, nil, nil)
            guard client >= 0 else {
                if !running { return }
                continue
            }
            // 每连接独立线程：未就绪区间的挂起等待不能阻塞 accept
            // （AVPlayer/VLC 会并行发起多个 Range 请求）
            let connection = Thread { [weak self] in
                self?.handleConnection(fd: client)
            }
            connection.stackSize = 256 * 1024
            connection.start()
        }
    }

    private func handleConnection(fd: Int32) {
        defer { close(fd) }
        guard let request = readRequest(fd: fd) else { return }

        // GET /stream/<taskID>/<fileID>
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "stream" else {
            writeResponse(fd: fd, status: "404 Not Found", headers: [:], body: Data())
            return
        }
        let taskID = parts.dropFirst(1).dropLast(1).joined(separator: "/")
        guard let fileID = Int(parts.last ?? "") else {
            writeResponse(fd: fd, status: "404 Not Found", headers: [:], body: Data())
            return
        }
        lock.lock()
        let stream = streams["\(taskID)|\(fileID)"]
        lock.unlock()
        guard let stream else {
            writeResponse(fd: fd, status: "404 Not Found", headers: [:], body: Data())
            return
        }
        let total = stream.totalSize
        guard total > 0 else {
            writeResponse(fd: fd, status: "416 Range Not Satisfiable", headers: [:], body: Data())
            return
        }

        // 解析 Range（RFC 7233）
        let range = parseRange(request.range, total: total)
        switch range {
        case .invalid:
            writeResponse(fd: fd, status: "416 Range Not Satisfiable",
                          headers: ["Content-Range": "bytes */\(total)"], body: Data())
        case .full:
            streamBytes(fd: fd, stream: stream, from: 0, to: total - 1, partial: false)
        case .bytes(let start, let end):
            streamBytes(fd: fd, stream: stream, from: start, to: end, partial: true)
        }
    }

    enum ParsedRange {
        case full
        case bytes(Int64, Int64)
        case invalid
    }

    /// bytes=start-end / bytes=start- / bytes=-suffix
    func parseRange(_ header: String?, total: Int64) -> ParsedRange {
        guard let header, header.hasPrefix("bytes=") else { return .full }
        let spec = String(header.dropFirst("bytes=".count)).trimmingCharacters(in: .whitespaces)
        let seg = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard seg.count == 2, spec.hasPrefix("-") == false || seg[0].isEmpty else { return .invalid }

        if seg[0].isEmpty {
            // suffix: 最后 N 字节
            guard let n = Int64(seg[1]), n > 0 else { return .invalid }
            let start = max(0, total - n)
            return .bytes(start, total - 1)
        }
        guard let start = Int64(seg[0]), start >= 0, start < total else { return .invalid }
        if seg[1].isEmpty { return .bytes(start, total - 1) }
        guard let end = Int64(seg[1]) else { return .invalid }
        let clampedEnd = min(end, total - 1)
        guard clampedEnd >= start else { return .invalid }
        return .bytes(start, clampedEnd)
    }

    /// 流式发送 [from, to]：readyRun 驱动；未就绪挂起等待（≤ stallTimeout）。
    private func streamBytes(fd: Int32, stream: Stream, from: Int64, to: Int64, partial: Bool) {
        let length = to - from + 1
        var headers: [String: String] = [
            "Content-Type": "video/mp4",
            "Accept-Ranges": "bytes",
            "Connection": "close",
        ]
        if partial {
            headers["Content-Range"] = "bytes \(from)-\(to)/\(stream.totalSize)"
        }
        let head = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
            + headers.map { "\($0.key): \($0.value)\r\n" }.joined()
            + "Content-Length: \(length)\r\n\r\n"
        guard writeAll(fd: fd, data: Data(head.utf8)) else { return }

        var pos = from
        var stallStart: Date?
        while pos <= to {
            let want = min(256 * 1024, to - pos + 1)
            let ready = stream.readyRun(pos, want)
            if ready <= 0 {
                // 未就绪：等待 piece 下载
                if stallStart == nil { stallStart = Date() }
                if Date().timeIntervalSince(stallStart!) > stallTimeout { return }
                Thread.sleep(forTimeInterval: 0.15)
                continue
            }
            stallStart = nil
            guard let data = stream.reader(pos, ready), !data.isEmpty else { return }
            guard writeAll(fd: fd, data: data) else { return }
            pos += Int64(data.count)
        }
    }

    // MARK: - socket 基元

    private struct RawRequest {
        let path: String
        let range: String?
    }

    private func readRequest(fd: Int32) -> RawRequest? {
        var buffer = [UInt8]()
        var byte: UInt8 = 0
        var total: Int = 0
        // 读到 \r\n\r\n（请求头结束）
        while total < 16 * 1024 {
            var chunk = [UInt8](repeating: 0, count: 1)
            let n = recv(fd, &chunk, 1, 0)
            guard n == 1 else { return nil }
            byte = chunk[0]
            buffer.append(byte)
            total += 1
            if buffer.count >= 4,
               buffer[buffer.count - 4] == 13, buffer[buffer.count - 3] == 10,
               buffer[buffer.count - 2] == 13, buffer[buffer.count - 1] == 10 {
                break
            }
        }
        guard let text = String(bytes: buffer, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        lines.removeFirst()
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else { return nil }
        let path = String(tokens[1])
        let range = lines.first(where: { $0.lowercased().hasPrefix("range:") })?
            .dropFirst("range:".count).trimmingCharacters(in: CharacterSet.whitespaces)
        return RawRequest(path: path, range: range.map(String.init))
    }

    private func writeResponse(fd: Int32, status: String, headers: [String: String], body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Connection: close\r\n"
        head += headers.map { "\($0.key): \($0.value)\r\n" }.joined()
        head += "Content-Length: \(body.count)\r\n\r\n"
        _ = writeAll(fd: fd, data: Data(head.utf8))
        _ = writeAll(fd: fd, data: body)
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        var sent = 0
        let total = data.count
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress else { return false }
            while sent < total {
                #if canImport(Glibc)
                let n = send(fd, base + sent, total - sent, Int32(MSG_NOSIGNAL))
                #else
                var yes: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                let n = send(fd, base + sent, total - sent, 0)
                #endif
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private var errnoText: String {
        String(cString: strerror(errno))
    }

    private func sanitized(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "_")
    }

    public enum ServerError: Error, LocalizedError {
        case socketFailed(String)
        case bindFailed(String)
        case listenFailed(String)

        public var errorDescription: String? {
            switch self {
            case .socketFailed(let e): return "socket 创建失败：\(e)"
            case .bindFailed(let e): return "127.0.0.1 绑定失败：\(e)"
            case .listenFailed(let e): return "listen 失败：\(e)"
            }
        }
    }
}
