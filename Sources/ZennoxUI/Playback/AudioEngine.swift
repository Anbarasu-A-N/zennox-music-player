#if canImport(SwiftUI) && canImport(AVFoundation)
import AVFoundation

/// AVAudioEngine player with gapless playback: the next file is scheduled on the same player node
/// before the current one ends, when both share a format. Decodes with Apple's own codecs
/// (FLAC, ALAC, AAC, MP3, WAV, AIFF); lossless sources are decoded without lossy conversion and the
/// system mixer resamples only if the output device runs at a different rate.
@MainActor
final class AudioEngine {
    private struct Segment {
        let file: AVAudioFile
        let startFrame: AVAudioFramePosition
        let frames: AVAudioFramePosition
        let token: Int
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var connectedFormat: AVAudioFormat?
    private var segments: [Segment] = []
    /// Player sample time at which the current segment began (sum of finished segments).
    private var framesBeforeCurrent: AVAudioFramePosition = 0
    private var generation = 0
    private var pausedAt: Double?

    /// Called on the main actor when a scheduled segment has fully played.
    var onSegmentFinished: ((Int) -> Void)?

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(timePitch, to: engine.mainMixerNode, format: nil)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        #endif
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recoverFromConfigurationChange() }
        }
    }

    var outputSampleRate: Double { engine.outputNode.outputFormat(forBus: 0).sampleRate }
    var isPlaying: Bool { player.isPlaying && pausedAt == nil }
    var currentToken: Int? { segments.first?.token }
    var hasPrescheduledNext: Bool { segments.count > 1 }
    var prescheduledToken: Int? { segments.count > 1 ? segments[1].token : nil }

    var rate: Float {
        get { timePitch.rate }
        set { timePitch.rate = min(2, max(0.5, newValue)) }
    }

    /// Seconds into the current file.
    var currentTime: Double {
        if let pausedAt { return pausedAt }
        guard let segment = segments.first, let format = connectedFormat else { return 0 }
        guard let nodeTime = player.lastRenderTime, let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            return Double(segment.startFrame) / format.sampleRate
        }
        let frame = playerTime.sampleTime - framesBeforeCurrent + segment.startFrame
        return Double(min(max(0, frame), segment.file.length)) / format.sampleRate
    }

    /// Starts `file` at `seconds`, replacing anything scheduled.
    func play(_ file: AVAudioFile, from seconds: Double = 0, token: Int, paused: Bool = false) throws {
        generation += 1
        player.stop()
        segments = []
        framesBeforeCurrent = 0
        if connectedFormat != file.processingFormat {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: timePitch, format: file.processingFormat)
            connectedFormat = file.processingFormat
        }
        let start = min(AVAudioFramePosition(max(0, seconds) * file.processingFormat.sampleRate), max(0, file.length - 1))
        schedule(file, from: start, token: token)
        #if os(iOS)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        if !engine.isRunning { try engine.start() }
        if paused {
            pausedAt = Double(start) / file.processingFormat.sampleRate
        } else {
            pausedAt = nil
            player.play()
        }
    }

    /// Gapless: queue `file` right after the current one. Returns false when formats differ
    /// (the player then starts it when the current track ends, with a tiny gap).
    @discardableResult
    func enqueueNext(_ file: AVAudioFile, token: Int) -> Bool {
        guard segments.count == 1, file.processingFormat == connectedFormat else { return false }
        schedule(file, from: 0, token: token)
        return true
    }

    /// Removes a pre-scheduled next track (the queue changed) by restarting the current one in place.
    func dropPrescheduled() throws {
        guard segments.count > 1, let current = segments.first else { return }
        let wasPaused = pausedAt != nil
        try play(current.file, from: currentTime, token: current.token, paused: wasPaused)
    }

    func pause() {
        guard pausedAt == nil, !segments.isEmpty else { return }
        pausedAt = currentTime
        player.pause()
    }

    func resume() throws {
        guard pausedAt != nil else { return }
        if !engine.isRunning { try engine.start() }
        pausedAt = nil
        player.play()
    }

    func seek(to seconds: Double) throws {
        guard let current = segments.first else { return }
        try play(current.file, from: seconds, token: current.token, paused: pausedAt != nil)
    }

    func stop() {
        generation += 1
        player.stop()
        segments = []
        pausedAt = nil
    }

    private func schedule(_ file: AVAudioFile, from start: AVAudioFramePosition, token: Int) {
        let frames = max(0, file.length - start)
        segments.append(Segment(file: file, startFrame: start, frames: frames, token: token))
        let gen = generation
        player.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(frames), at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.segmentFinished(token: token, generation: gen) }
        }
    }

    private func segmentFinished(token: Int, generation gen: Int) {
        guard gen == generation, let first = segments.first, first.token == token else { return }
        framesBeforeCurrent += first.frames
        segments.removeFirst()
        onSegmentFinished?(token)
    }

    /// Output device changed (headphones, AirPlay, sample rate): the engine stops; resume in place.
    private func recoverFromConfigurationChange() {
        guard let current = segments.first else { return }
        let time = currentTime
        let wasPaused = pausedAt != nil || !player.isPlaying
        try? play(current.file, from: time, token: current.token, paused: wasPaused)
    }
}
#endif
