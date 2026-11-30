#if canImport(SwiftUI) && canImport(AVFoundation)
import AVFoundation
import Foundation
import Observation
import ZennoxCore

/// Playback state for the UI: the queue (ZennoxCore), the audio engine and what is on screen.
@MainActor
@Observable
public final class PlayerModel {
    public private(set) var queue = PlaybackQueue()
    public private(set) var current: TrackRow?
    public private(set) var isPlaying = false
    public private(set) var position: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var rate: Float = 1
    public private(set) var outputSampleRate: Double = 0
    public var message: String?
    /// 0…1 while a Google Drive song is being fetched before it can play.
    public private(set) var bufferingProgress: Double?
    /// Set by the app when Google Drive is connected.
    @ObservationIgnored public var driveCache: DriveFileCache?
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var prefetching: String?

    @ObservationIgnored private let engine = AudioEngine()
    @ObservationIgnored private let locate: (TrackID) -> PlaybackLocation?
    @ObservationIgnored private let didPlay: (TrackID, Int64) -> Void
    @ObservationIgnored private var rows: [TrackID: TrackRow] = [:]
    @ObservationIgnored private var scopes: [String: SecurityScopedBookmark.ScopedAccess] = [:]
    @ObservationIgnored private var tokenTrack: [Int: TrackID] = [:]
    @ObservationIgnored private var nextToken = 0
    @ObservationIgnored private var recordedCurrent = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    #if canImport(MediaPlayer)
    @ObservationIgnored private var nowPlaying: NowPlayingController?
    #endif
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var resumeAfterInterruption = false
    /// Called after a play is recorded, so lists like Recently Played can refresh.
    @ObservationIgnored public var onPlayRecorded: (() -> Void)?

    /// A play counts after 30 s, or when a shorter track finishes.
    static let countAsPlayedAfter: Double = 30

    public init(locate: @escaping (TrackID) -> PlaybackLocation?, didPlay: @escaping (TrackID, Int64) -> Void) {
        self.locate = locate
        self.didPlay = didPlay
        engine.onSegmentFinished = { [weak self] token in self?.segmentFinished(token) }
        #if canImport(MediaPlayer)
        nowPlaying = NowPlayingController(player: self)
        #endif
        observeAudioSession()
    }

    public var hasTrack: Bool { current != nil }
    public var upNext: [TrackRow] { queue.upNext.compactMap { rows[$0] } }

    // MARK: Commands

    /// Plays `tracks` starting at `index` (the list becomes the queue).
    public func play(_ tracks: [TrackRow], startAt index: Int) {
        remember(tracks)
        queue.load(tracks.map(\.id), startAt: index, shuffle: queue.isShuffled)
        startCurrent()
    }

    public func playNext(_ tracks: [TrackRow]) {
        remember(tracks)
        let wasEmpty = queue.isEmpty
        queue.playNext(tracks.map(\.id))
        if wasEmpty { startCurrent() } else { refreshPrescheduled() }
    }

    public func addToQueue(_ tracks: [TrackRow]) {
        remember(tracks)
        let wasEmpty = queue.isEmpty
        queue.append(tracks.map(\.id))
        if wasEmpty { startCurrent() } else { refreshPrescheduled() }
    }

    public func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    public func pause() {
        guard current != nil, isPlaying else { return }
        engine.pause()
        isPlaying = false
        position = engine.currentTime
        stopTicker()
        publishNowPlaying()
    }

    public func resume() {
        guard current != nil, !isPlaying else { return }
        do {
            if engine.currentToken == nil { startCurrent(at: position); return }
            try engine.resume()
            isPlaying = true
            startTicker()
            publishNowPlaying()
        } catch {
            message = "Couldn’t resume playback: \(error.localizedDescription)"
        }
    }

    public func next() {
        recordIfListenedEnough()
        guard queue.advance(userInitiated: true) != nil else { return }
        startCurrent()
    }

    /// Restarts the current song after 3 s; otherwise goes to the previous one.
    public func previous() {
        if engine.currentTime > 3 || queue.position == 0 && queue.repeatMode != .all {
            seek(to: 0)
            return
        }
        recordIfListenedEnough()
        queue.back()
        startCurrent()
    }

    public func seek(to seconds: Double) {
        do {
            try engine.seek(to: min(max(0, seconds), duration))
            position = engine.currentTime
            refreshPrescheduled()
            publishNowPlaying()
        } catch {
            message = "Couldn’t seek: \(error.localizedDescription)"
        }
    }

    public func toggleShuffle() {
        queue.setShuffle(!queue.isShuffled)
        refreshPrescheduled()
    }

    public func cycleRepeat() {
        let modes = RepeatMode.allCases
        queue.repeatMode = modes[(modes.firstIndex(of: queue.repeatMode)! + 1) % modes.count]
        refreshPrescheduled()
    }

    public func setRate(_ newRate: Float) {
        engine.rate = newRate
        rate = engine.rate
        publishNowPlaying()
    }

    // MARK: Engine plumbing

    private func remember(_ tracks: [TrackRow]) {
        for t in tracks { rows[t.id] = t }
    }

    /// Starts the queue's current track; unplayable tracks are skipped (each at most once).
    private func startCurrent(at seconds: Double = 0, attempts: Int = 0) {
        guard let id = queue.current else { stopEverything(); return }
        download?.cancel()
        download = nil
        bufferingProgress = nil
        recordedCurrent = false
        current = rows[id]
        do {
            let file = try openFile(id)
            let token = newToken(for: id)
            try engine.play(file, from: seconds, token: token)
            duration = Double(file.length) / file.processingFormat.sampleRate
            position = seconds
            outputSampleRate = engine.outputSampleRate
            isPlaying = true
            startTicker()
            refreshPrescheduled()
            publishNowPlaying()
        } catch PlaybackError.needsDownload(let ref) {
            beginDownload(ref, for: id, resumeAt: seconds, attempts: attempts)
        } catch {
            message = "Can’t play “\(rows[id]?.title ?? "this song")”: \(Self.describe(error))"
            if attempts + 1 < queue.items.count, queue.advance(userInitiated: true) != nil {
                startCurrent(attempts: attempts + 1)
            } else {
                stopEverything()
            }
        }
    }

    /// A Drive song isn't cached yet: fetch it (showing progress), then play it if it's still current.
    private func beginDownload(_ ref: DriveFileRef, for id: TrackID, resumeAt seconds: Double, attempts: Int) {
        guard let cache = driveCache else {
            message = "Connect Google Drive in Sources to play this song."
            stopEverything(keepCurrent: true)
            return
        }
        engine.stop()
        isPlaying = false
        stopTicker()
        bufferingProgress = 0
        duration = Double(rows[id]?.durationMs ?? 0) / 1000
        position = seconds
        publishNowPlaying()
        download = Task { [weak self] in
            do {
                _ = try await cache.fetch(ref) { fraction in
                    Task { @MainActor in
                        if self?.queue.current == id { self?.bufferingProgress = fraction }
                    }
                }
                guard let self, !Task.isCancelled, self.queue.current == id else { return }
                self.bufferingProgress = nil
                self.startCurrent(at: seconds, attempts: attempts)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.queue.current == id else { return }
                self.bufferingProgress = nil
                self.message = "Couldn’t download “\(self.rows[id]?.title ?? "this song")” from Google Drive: \(Self.describe(error))"
                if self.queue.advance(userInitiated: true) != nil { self.startCurrent() } else { self.stopEverything(keepCurrent: true) }
            }
        }
    }

    /// Keeps the engine's pre-scheduled next track in line with the queue (gapless). A Drive song
    /// that isn't cached yet is fetched in the background and scheduled once it arrives.
    private func refreshPrescheduled() {
        let wanted = queue.peekNext()
        let scheduled = engine.prescheduledToken.flatMap { tokenTrack[$0] }
        if scheduled == wanted, engine.hasPrescheduledNext { return }
        if engine.hasPrescheduledNext { try? engine.dropPrescheduled() }
        guard let wanted else { return }
        do {
            let file = try openFile(wanted)
            engine.enqueueNext(file, token: newToken(for: wanted))
        } catch PlaybackError.needsDownload(let ref) {
            prefetch(ref, for: wanted)
        } catch {
            return
        }
    }

    private func prefetch(_ ref: DriveFileRef, for id: TrackID) {
        guard let cache = driveCache, prefetching != ref.fileID else { return }
        prefetching = ref.fileID
        Task { [weak self] in
            _ = try? await cache.fetch(ref)
            guard let self else { return }
            self.prefetching = nil
            if self.queue.peekNext() == id { self.refreshPrescheduled() }
        }
    }

    private func segmentFinished(_ token: Int) {
        if let finished = tokenTrack[token], !recordedCurrent { record(finished, ms: Int64(duration * 1000)) }
        tokenTrack[token] = nil
        guard queue.advance(userInitiated: false) != nil else {
            stopEverything(keepCurrent: true)
            return
        }
        if let playingToken = engine.currentToken, let playing = tokenTrack[playingToken], playing == queue.current {
            // Gapless hand-over already happened inside the engine.
            recordedCurrent = false
            current = rows[playing]
            duration = (try? openFile(playing)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? duration
            position = 0
            refreshPrescheduled()
            publishNowPlaying()
        } else {
            startCurrent()
        }
    }

    private func openFile(_ id: TrackID) throws -> AVAudioFile {
        guard let location = locate(id) else { throw PlaybackError.notInLibrary }
        switch location {
        case .googleDrive(let ref):
            guard let url = driveCache?.cachedURL(ref) else { throw PlaybackError.needsDownload(ref) }
            return try AVAudioFile(forReading: url)
        case .local(let path, _, let token):
            if let token, scopes[token] == nil { scopes[token] = try? SecurityScopedBookmark.open(token) }
            return try AVAudioFile(forReading: URL(fileURLWithPath: path))
        }
    }

    private func newToken(for id: TrackID) -> Int {
        nextToken += 1
        tokenTrack[nextToken] = id
        return nextToken
    }

    private func recordIfListenedEnough() {
        guard let id = current?.id, !recordedCurrent, engine.currentTime >= Self.countAsPlayedAfter else { return }
        record(id, ms: Int64(engine.currentTime * 1000))
    }

    private func record(_ id: TrackID, ms: Int64) {
        recordedCurrent = true
        didPlay(id, ms)
        onPlayRecorded?()
    }

    private func stopEverything(keepCurrent: Bool = false) {
        download?.cancel()
        download = nil
        bufferingProgress = nil
        engine.stop()
        isPlaying = false
        stopTicker()
        position = 0
        if !keepCurrent { current = nil; duration = 0 }
        publishNowPlaying()
    }

    private func publishNowPlaying() {
        #if canImport(MediaPlayer)
        nowPlaying?.update(track: current, isPlaying: isPlaying, position: position, duration: duration, rate: rate)
        #endif
    }

    /// iPhone: pause for calls/Siri/other apps and resume afterwards when the system says so;
    /// pause when headphones are unplugged so audio never jumps to the speaker.
    private func observeAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    self.resumeAfterInterruption = self.isPlaying
                    self.pause()
                case .ended:
                    if options.contains(.shouldResume), self.resumeAfterInterruption { self.resume() }
                    self.resumeAfterInterruption = false
                default:
                    break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                if reason == .oldDeviceUnavailable { self?.pause() }
            }
        })
        #endif
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                self.position = self.engine.currentTime
                if self.position >= Self.countAsPlayedAfter { self.recordIfListenedEnough() }
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PlaybackError.notInLibrary: return "it is no longer in the library."
        default:
            let ns = error as NSError
            if ns.domain == NSOSStatusErrorDomain || ns.domain == "com.apple.coreaudio.avfaudio" {
                return "this format isn’t supported on this device yet (Ogg Vorbis/Opus arrive later)."
            }
            return ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError
                ? "the file is missing." : ns.localizedDescription
        }
    }
}

enum PlaybackError: Error {
    case notInLibrary
    case needsDownload(DriveFileRef)
}
#endif
