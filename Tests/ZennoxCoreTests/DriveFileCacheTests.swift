import XCTest
@testable import ZennoxCore

final class DriveFileCacheTests: XCTestCase {
    private var fake: FakeDrive!
    private var drive: GoogleDriveClient!
    private var dir: URL!

    override func setUpWithError() throws {
        fake = FakeDrive()
        let secure = InMemorySecureStore()
        try secure.write("google.refresh.default", "1//grant")
        let transport = DriveTransport(drive: fake)
        let tokens = GoogleTokenManager(config: GoogleOAuthConfig(clientID: "cid", redirectURI: "http://127.0.0.1/cb"),
                                        store: secure, transport: transport)
        drive = GoogleDriveClient(tokens: tokens, transport: transport, maxAttempts: 2, sleep: { _ in }, jitter: { 0 })
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zennox-cache-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func put(_ id: String, size: Int) -> (DriveFileRef, [UInt8]) {
        let bytes: [UInt8] = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ id.count) }
        fake.files[id] = .init(name: "\(id).flac", mime: "audio/flac", bytes: bytes, md5: MD5.hex(bytes), modified: "2026-11-01T10:00:00Z")
        return (DriveFileRef(fileID: id, accountID: "a", fileExtension: "flac", size: Int64(size), md5: MD5.hex(bytes)), bytes)
    }

    func testDownloadsInChunksVerifiesAndReusesCache() async throws {
        let (ref, bytes) = put("song", size: 200_000)
        let cache = DriveFileCache(directory: dir, drive: drive, chunkBytes: 64 * 1024)
        XCTAssertNil(cache.cachedURL(ref))
        let url = try await cache.fetch(ref)
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), bytes)
        XCTAssertEqual(url.pathExtension, "flac")
        XCTAssertEqual(fake.count("song?alt=media"), 4)  // 200 000 bytes in 64 KiB chunks

        _ = try await cache.fetch(ref)
        XCTAssertEqual(fake.count("song?alt=media"), 4)  // second play: no network
        XCTAssertNotNil(cache.cachedURL(ref))
    }

    func testResumesAPartialDownload() async throws {
        let (ref, bytes) = put("song", size: 200_000)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(bytes[0..<65_536]).write(to: dir.appendingPathComponent("song.flac.part"))
        let cache = DriveFileCache(directory: dir, drive: drive, chunkBytes: 64 * 1024)
        let url = try await cache.fetch(ref)
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), bytes)
        XCTAssertEqual(fake.count("song?alt=media"), 3)  // only the missing part was fetched
    }

    func testChecksumMismatchKeepsNothing() async throws {
        let (good, _) = put("song", size: 10_000)
        let bad = DriveFileRef(fileID: good.fileID, accountID: "a", fileExtension: "flac", size: good.size, md5: "00000000000000000000000000000000")
        let cache = DriveFileCache(directory: dir, drive: drive)
        do { _ = try await cache.fetch(bad); XCTFail("expected mismatch") } catch {
            XCTAssertEqual(error as? DriveCacheError, .checksumMismatch)
        }
        XCTAssertNil(cache.cachedURL(good))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("song.flac.part").path))
    }

    func testEvictsOldestToStayUnderLimitButKeepsTheFileJustFetched() async throws {
        let cache = DriveFileCache(directory: dir, drive: drive, chunkBytes: 64 * 1024, maxBytes: 300_000)
        var refs: [DriveFileRef] = []
        for id in ["a1", "b2", "c3"] {
            let (ref, _) = put(id, size: 200_000)
            refs.append(ref)
            _ = try await cache.fetch(ref)
        }
        XCTAssertNotNil(cache.cachedURL(refs[2]))
        XCTAssertNil(cache.cachedURL(refs[0]))
        let used = await cache.usedBytes()
        XCTAssertLessThanOrEqual(used, 300_000)
        try await cache.clear()
        XCTAssertNil(cache.cachedURL(refs[2]))
    }

    func testUnknownSizeStopsAtEndOfFile() async throws {
        let (known, bytes) = put("song", size: 64 * 1024 * 2)  // exact multiple of the chunk size
        let ref = DriveFileRef(fileID: known.fileID, accountID: "a", fileExtension: "flac", size: nil, md5: nil)
        let cache = DriveFileCache(directory: dir, drive: drive, chunkBytes: 64 * 1024)
        let url = try await cache.fetch(ref)
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), bytes)
    }
}
