import XCTest
@testable import MeriCore

/// M4-1 / M4-3：观看历史、断点续播、追剧与有更新判定。
final class PlaybackStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meriplay-playback-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func makeStore() -> PlaybackStore {
        PlaybackStore(store: JSONFileStore(directory: dir))
    }

    private func entry(id: String, position: Double, duration: Double,
                       url: String = "https://cdn.example.local/v.m3u8") -> WatchHistoryEntry {
        WatchHistoryEntry(
            id: id, sourceId: "fongmi.a", originId: "vod-1", title: "测试剧集",
            episodeName: "第1集", position: position, duration: duration,
            playbackURL: URL(string: url)!, playbackHeaders: ["Referer": "https://site.example.local/"]
        )
    }

    func testRecordProgressAndContinueWatching() {
        let store = makeStore()
        let id = WatchHistoryEntry.makeID(sourceId: "fongmi.a", originId: "vod-1",
                                          lineName: "线路1", episodeName: "第1集")
        store.record(entry(id: id, position: 120, duration: 1000))
        XCTAssertEqual(store.allHistory().count, 1)
        XCTAssertEqual(store.entry(id: id)?.progress ?? -1, 0.12, accuracy: 0.001)
        XCTAssertEqual(store.continueWatching().count, 1)
        XCTAssertEqual(store.continueWatching().first?.playbackHeaders["Referer"],
                       "https://site.example.local/")

        store.updateProgress(id: id, position: 960, duration: 1000)
        XCTAssertTrue(store.continueWatching().isEmpty, "超过 95% 不应作为继续观看候选")

        store.updateProgress(id: id, position: 0, duration: 1000)
        XCTAssertTrue(store.continueWatching().isEmpty, "低于 2% 不应作为继续观看候选")
    }

    func testPersistenceAcrossReload() {
        let first = makeStore()
        first.record(entry(id: "h1", position: 30, duration: 120))
        let second = makeStore()
        XCTAssertEqual(second.entry(id: "h1")?.position, 30)
        XCTAssertEqual(second.continueWatching().first?.id, "h1")
        second.clearHistory()
        XCTAssertTrue(makeStore().allHistory().isEmpty)
    }

    func testFollowToggleAndUpdateDetection() {
        let store = makeStore()
        let follow = FollowEntry(id: "fongmi.a::vod-9", sourceId: "fongmi.a",
                                 originId: "vod-9", title: "连载中", remark: "更新至 12 集",
                                 lastSeenRemark: "更新至 12 集")
        XCTAssertTrue(store.toggleFollow(follow))
        XCTAssertTrue(store.isFollowed(id: follow.id))
        XCTAssertFalse(store.allFollows().first!.hasUpdate)

        store.updateRemark(id: follow.id, remark: "更新至 13 集")
        XCTAssertTrue(store.allFollows().first!.hasUpdate)
        store.markRemarkSeen(id: follow.id, remark: "更新至 13 集")
        XCTAssertFalse(store.allFollows().first!.hasUpdate)

        XCTAssertFalse(store.toggleFollow(follow))
        XCTAssertFalse(store.isFollowed(id: follow.id))
        XCTAssertTrue(makeStore().allFollows().isEmpty)
    }

    func testHistoryLimit() {
        let store = makeStore()
        for i in 0..<(PlaybackStore.historyLimit + 5) {
            store.record(entry(id: "h\(i)", position: 10, duration: 100))
        }
        XCTAssertEqual(store.allHistory().count, PlaybackStore.historyLimit)
        XCTAssertNil(store.entry(id: "h0"))
    }
}
