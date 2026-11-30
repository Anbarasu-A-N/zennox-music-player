import XCTest
@testable import ZennoxCore

final class PlaybackQueueTests: XCTestCase {
    private let t = (1...6).map { TrackID(rawValue: Int64($0)) }

    func testPlaysListFromTappedTrackAndStopsAtEnd() {
        var q = PlaybackQueue()
        q.load(Array(t[0..<3]), startAt: 1)
        XCTAssertEqual(q.current, t[1])
        XCTAssertEqual(q.upNext, [t[2]])
        XCTAssertEqual(q.peekNext(), t[2])
        XCTAssertEqual(q.advance(userInitiated: false), t[2])
        XCTAssertNil(q.peekNext())
        XCTAssertNil(q.advance(userInitiated: false))
        XCTAssertEqual(q.current, t[2])  // stays on the last track
    }

    func testRepeatAllWrapsBothWays() {
        var q = PlaybackQueue()
        q.load(Array(t[0..<3]), startAt: 2)
        q.repeatMode = .all
        XCTAssertEqual(q.peekNext(), t[0])
        XCTAssertEqual(q.advance(userInitiated: false), t[0])
        XCTAssertEqual(q.back(), t[2])
    }

    func testRepeatOneRepeatsOnEndButNextButtonSkips() {
        var q = PlaybackQueue()
        q.load(Array(t[0..<3]), startAt: 0)
        q.repeatMode = .one
        XCTAssertEqual(q.peekNext(), t[0])
        XCTAssertEqual(q.advance(userInitiated: false), t[0])
        XCTAssertEqual(q.advance(userInitiated: true), t[1])
    }

    func testShuffleKeepsCurrentFirstIsReproducibleAndUnshuffleRestoresOrder() {
        var rngA = SplitMix64(seed: 42), rngB = SplitMix64(seed: 42)
        var a = PlaybackQueue(), b = PlaybackQueue()
        a.load(t, startAt: 3, shuffle: true, using: &rngA)
        b.load(t, startAt: 3, shuffle: true, using: &rngB)
        XCTAssertEqual(a, b)                       // same seed, same order
        XCTAssertEqual(a.current, t[3])            // current keeps playing
        XCTAssertEqual(Set(a.upNext), Set(t).subtracting([t[3]]))
        XCTAssertEqual(a.upNext.count, 5)          // every track exactly once
        a.advance(userInitiated: true)
        let playing = a.current
        a.setShuffle(false)
        XCTAssertEqual(a.current, playing)
        XCTAssertEqual(a.order, Array(0..<6))
    }

    func testPlayNextAppendAndRemove() {
        var q = PlaybackQueue()
        q.load([t[0], t[1]], startAt: 0)
        q.playNext([t[4]])
        q.append([t[5]])
        XCTAssertEqual(q.upNext, [t[4], t[1], t[5]])
        q.removeFromUpNext(at: 1)
        XCTAssertEqual(q.upNext, [t[4], t[5]])
        q.jump(toUpNextIndex: 1)
        XCTAssertEqual(q.current, t[5])
    }

    func testEmptyQueueIsSafe() {
        var q = PlaybackQueue()
        XCTAssertNil(q.advance(userInitiated: true))
        XCTAssertNil(q.back())
        XCTAssertNil(q.peekNext())
        q.setShuffle(true)
        q.append([t[0]])
        XCTAssertEqual(q.current, t[0])
        q.clear()
        XCTAssertTrue(q.isEmpty)
    }
}

final class PlaybackLocationTests: XCTestCase {
    func testLocalAndDriveLocations() throws {
        let store = try LibraryStore(database: SQLiteDatabase(path: ":memory:"))
        let local = try store.addSource(kind: .local, displayName: "Mac")
        let root = try store.addRoot(source: local, kind: .folder, displayPath: "/Music", accessToken: "grant")
        let song = try store.upsertLocalTrack(TrackInput(externalID: "x", path: "/Music/a.flac", title: "A", codec: .flac),
                                              source: local, root: root, identity: nil, modified: 1)
        XCTAssertEqual(try store.playbackLocation(song), .local(path: "/Music/a.flac", rootPath: "/Music", rootAccessToken: "grant"))

        let drive = try store.addSource(kind: .googleDrive, accountID: "0612", displayName: "me")
        let remote = try store.upsertTrack(TrackInput(externalID: "1AbC", title: "B", codec: .alac, fileSize: 99, mimeType: "audio/mp4"), in: drive)
        try store.setRemoteInfo(remote, contentHash: "md5:abc", modified: 1)
        XCTAssertEqual(try store.playbackLocation(remote),
                       .googleDrive(DriveFileRef(fileID: "1AbC", accountID: "0612", fileExtension: "m4a", size: 99, md5: "abc")))
        XCTAssertEqual(DriveFileRef.fileExtension(codec: .pcm, mimeType: "audio/x-aiff"), "aiff")

        try store.removeSource(drive)
        XCTAssertNil(try store.playbackLocation(remote))
        XCTAssertEqual(try store.source(kind: .local)?.id, local)
        XCTAssertNil(try store.source(kind: .googleDrive))
        XCTAssertNil(try store.playbackLocation(TrackID(rawValue: 999)))
    }
}
