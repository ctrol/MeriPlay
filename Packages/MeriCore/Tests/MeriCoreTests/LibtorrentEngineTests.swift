import XCTest
@testable import MeriCore

/// libtorrent 引擎测试（M2-3）：真实 session 创建/磁力添加/状态轮询/移除。
/// 不依赖外网：磁力指向不可达 tracker，仅验证 API 链路与状态机映射。
final class LibtorrentEngineTests: XCTestCase {

    private func makeEngine(name: String) throws -> LibtorrentEngine {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meri-bt-\(name)-\(UUID().uuidString)", isDirectory: true)
        return try LibtorrentEngine(savePath: dir)
    }

    func testSessionInitAndDestroy() throws {
        let engine = try makeEngine(name: "init")
        _ = engine.allTasks()   // 空任务
        // deinit 销毁 session（无崩溃即通过）
    }

    func testAddMagnetAndSnapshot() async throws {
        let engine = try makeEngine(name: "add")
        let magnet = MagnetParser.Magnet(
            infoHash: "0123456789abcdef0123456789abcdef01234567",
            displayName: "unit-test",
            trackers: ["http://127.0.0.1:1/announce"],
            isBase32: false
        )
        let task = try await engine.add(magnet: magnet, name: nil)
        XCTAssertEqual(task.id, "bt::0123456789abcdef0123456789abcdef01234567")

        // 状态轮询：磁力任务至少存在，infoHash 一致
        let snapshot = await engine.snapshot(taskID: task.id)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.infoHash.lowercased(), magnet.infoHash)
        _ = engine.allTasks()
    }

    func testDuplicateMagnetRejected() async throws {
        let engine = try makeEngine(name: "dup")
        let magnet = MagnetParser.Magnet(
            infoHash: "fedcba9876543210fedcba9876543210fedcba98",
            displayName: nil, trackers: [], isBase32: false
        )
        _ = try await engine.add(magnet: magnet, name: nil)
        do {
            _ = try await engine.add(magnet: magnet, name: nil)
            XCTFail("重复任务应被拒绝")
        } catch {
            guard case TorrentError.duplicateTask = error else {
                return XCTFail("应为 duplicateTask，实际 \(error)")
            }
        }
    }

    func testRemoveCleansSnapshot() async throws {
        let engine = try makeEngine(name: "remove")
        let magnet = MagnetParser.Magnet(
            infoHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            displayName: nil, trackers: [], isBase32: false
        )
        let task = try await engine.add(magnet: magnet, name: nil)
        try engine.remove(taskID: task.id)
        let after = await engine.snapshot(taskID: task.id)
        XCTAssertNil(after, "移除后快照应为 nil")
        XCTAssertThrowsError(try engine.remove(taskID: task.id)) { error in
            guard case TorrentError.taskNotFound = error else {
                return XCTFail("应为 taskNotFound")
            }
        }
    }

    func testAddTrackerValidatesURL() async throws {
        let engine = try makeEngine(name: "tracker")
        let magnet = MagnetParser.Magnet(
            infoHash: "1234567890abcdef1234567890abcdef12345678",
            displayName: nil, trackers: [], isBase32: false
        )
        let task = try await engine.add(magnet: magnet, name: nil)
        XCTAssertThrowsError(try engine.addTracker(taskID: task.id, url: "ftp://invalid/announce"))
        try engine.addTracker(taskID: task.id, url: "http://127.0.0.1:1/announce")
        _ = engine.dhtNodeCount()
        try engine.remove(taskID: task.id)
    }

    func testInvalidTorrentFileRejected() throws {
        let engine = try makeEngine(name: "badfile")
        let garbage = Data("not-a-torrent".utf8)
        let expect = expectation(description: "add throws")
        Task {
            do {
                _ = try await engine.add(torrentFile: garbage, name: nil)
            } catch {
                expect.fulfill()
            }
        }
        wait(for: [expect], timeout: 10)
    }

    func testStreamURLRequiresMetadata() async throws {
        let engine = try makeEngine(name: "stream")
        let magnet = MagnetParser.Magnet(
            infoHash: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            displayName: nil, trackers: [], isBase32: false
        )
        let task = try await engine.add(magnet: magnet, name: nil)
        // 元数据未就绪 → 无视频文件可起播
        do {
            _ = try await engine.streamURL(taskID: task.id, fileID: 0)
            // 若元数据意外就绪（不可能离线），允许通过
        } catch let error as TorrentError {
            guard case TorrentError.fileNotFound = error else {
                return XCTFail("应为 fileNotFound，实际 \(error)")
            }
        }
        try engine.remove(taskID: task.id)
    }
}
