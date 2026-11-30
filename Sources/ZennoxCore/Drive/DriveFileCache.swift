import Foundation

public enum DriveCacheError: Error, Equatable {
    case checksumMismatch
    case incomplete
}

/// Local copies of Drive songs for playback. Downloads in bounded chunks with HTTP Range, resumes
/// a partial download after interruption, verifies Drive's MD5 when known, and keeps the cache
/// under a size limit by evicting least-recently-played files. Only this directory is ever written.
public actor DriveFileCache {
    public nonisolated let directory: URL
    private let drive: GoogleDriveClient
    private let chunkBytes: Int
    private let maxBytes: Int64
    private var inFlight: [String: Task<URL, Error>] = [:]

    public init(directory: URL, drive: GoogleDriveClient, chunkBytes: Int = 4 << 20, maxBytes: Int64 = 2 << 30) {
        self.directory = directory
        self.drive = drive
        self.chunkBytes = max(64 * 1024, chunkBytes)
        self.maxBytes = maxBytes
    }

    public nonisolated func finalURL(_ ref: DriveFileRef) -> URL {
        directory.appendingPathComponent("\(ref.fileID).\(ref.fileExtension)")
    }

    /// A complete cached copy, if present (cheap: no network).
    public nonisolated func cachedURL(_ ref: DriveFileRef) -> URL? {
        let url = finalURL(ref)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Returns a complete local copy, downloading (or resuming) it if needed. Concurrent requests for
    /// the same file share one download. `progress` receives 0…1.
    public func fetch(_ ref: DriveFileRef, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        if let url = cachedURL(ref) {
            touch(url)
            return url
        }
        if let running = inFlight[ref.fileID] { return try await running.value }
        let task = Task { try await self.download(ref, progress: progress) }
        inFlight[ref.fileID] = task
        defer { inFlight[ref.fileID] = nil }
        let url = try await task.value
        try evict(keeping: url)
        return url
    }

    private func download(_ ref: DriveFileRef, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = directory.appendingPathComponent("\(ref.fileID).\(ref.fileExtension).part")
        if !fm.fileExists(atPath: partial.path) { fm.createFile(atPath: partial.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: partial)
        var offset: Int64 = 0
        do {
            offset = Int64(try handle.seekToEnd())  // resume where an earlier download stopped
            if let size = ref.size, offset > size {  // stale partial from a different version
                try handle.truncate(atOffset: 0)
                offset = 0
            }
            while true {
                try Task.checkCancellation()
                let bytes = try await drive.read(ref.fileID, offset: offset, length: chunkBytes)
                if !bytes.isEmpty {
                    try handle.write(contentsOf: Data(bytes))
                    offset += Int64(bytes.count)
                }
                if let size = ref.size, size > 0 { progress(min(1, Double(offset) / Double(size))) }
                if bytes.count < chunkBytes { break }
                if let size = ref.size, offset >= size { break }
            }
        } catch {
            try? handle.close()
            throw error
        }
        try handle.close()
        if let size = ref.size, offset != size {
            throw DriveCacheError.incomplete  // keep the partial file; the next fetch resumes it
        }
        if let expected = ref.md5?.lowercased() {
            guard try Self.md5(of: partial) == expected else {
                try? fm.removeItem(at: partial)
                throw DriveCacheError.checksumMismatch
            }
        }
        let final = finalURL(ref)
        try? fm.removeItem(at: final)
        try fm.moveItem(at: partial, to: final)
        progress(1)
        return final
    }

    /// Total bytes of complete cached files.
    public func usedBytes() -> Int64 {
        Self.completeFiles(in: directory).reduce(0) { $0 + $1.size }
    }

    /// Deletes every cached copy (the songs stay in the library and in Drive).
    public func clear() throws {
        for file in Self.completeFiles(in: directory) { try FileManager.default.removeItem(at: file.url) }
    }

    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func evict(keeping keep: URL) throws {
        var files = Self.completeFiles(in: directory).sorted { $0.modified < $1.modified }  // oldest first
        var total = files.reduce(0) { $0 + $1.size }
        while total > maxBytes, let oldest = files.first {
            files.removeFirst()
            if oldest.url.standardizedFileURL == keep.standardizedFileURL { continue }
            try FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    private static func completeFiles(in directory: URL) -> [(url: URL, size: Int64, modified: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension != "part" }.compactMap { url in
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            return (url, LocalFileSystem.int64(attrs[.size]) ?? 0, attrs[.modificationDate] as? Date ?? .distantPast)
        }
    }

    static func md5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = MD5()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hasher.update([UInt8](data)) }
        return hasher.finalizeHex()
    }
}
