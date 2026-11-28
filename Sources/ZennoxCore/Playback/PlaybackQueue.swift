import Foundation

public enum RepeatMode: String, Sendable, CaseIterable {
    case off, all, one
}

/// Deterministic, seedable RNG (SplitMix64) so shuffles are testable and reproducible.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The play queue: what is playing, what comes next, shuffle and repeat. Holds track IDs only
/// (references, never audio). Platform-independent so every player shell shares one behaviour.
public struct PlaybackQueue: Equatable, Sendable {
    /// Tracks in the order they were added.
    public private(set) var items: [TrackID] = []
    /// Play order: indices into `items`. Identity unless shuffled.
    public private(set) var order: [Int] = []
    /// Index into `order` of the current track.
    public private(set) var position: Int?
    public private(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off

    public init() {}

    public var current: TrackID? { position.map { items[order[$0]] } }
    public var isEmpty: Bool { items.isEmpty }

    /// Tracks after the current one, in play order (what an "Up Next" list shows).
    public var upNext: [TrackID] {
        guard let position else { return order.map { items[$0] } }
        return order[(position + 1)...].map { items[$0] }
    }

    /// Replaces the queue, e.g. playing a song from a list plays that list from there.
    public mutating func load<G: RandomNumberGenerator>(_ tracks: [TrackID], startAt start: Int, shuffle: Bool, using rng: inout G) {
        items = tracks
        order = Array(tracks.indices)
        position = tracks.isEmpty ? nil : min(max(0, start), tracks.count - 1)
        isShuffled = false
        if shuffle { setShuffle(true, using: &rng) }
    }

    public mutating func load(_ tracks: [TrackID], startAt start: Int, shuffle: Bool = false) {
        var rng = SystemRandomNumberGenerator()
        load(tracks, startAt: start, shuffle: shuffle, using: &rng)
    }

    /// Turning shuffle on keeps the current track playing and shuffles the rest after it.
    /// Turning it off returns to the original order, continuing from the current track.
    public mutating func setShuffle<G: RandomNumberGenerator>(_ on: Bool, using rng: inout G) {
        guard on != isShuffled else { return }
        let currentItem = position.map { order[$0] }
        if on {
            var rest = Array(items.indices).filter { $0 != currentItem }
            rest.shuffle(using: &rng)
            order = (currentItem.map { [$0] } ?? []) + rest
            position = currentItem == nil ? (order.isEmpty ? nil : 0) : 0
        } else {
            order = Array(items.indices)
            position = currentItem
        }
        isShuffled = on
    }

    public mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    /// What plays after the current track ends naturally (used to pre-schedule gapless playback).
    public func peekNext() -> TrackID? {
        guard let position else { return nil }
        if repeatMode == .one { return current }
        if position + 1 < order.count { return items[order[position + 1]] }
        return repeatMode == .all && !order.isEmpty ? items[order[0]] : nil
    }

    /// Moves forward. A track ending on its own honours "repeat one"; the Next button skips anyway.
    /// Returns nil (and stops at the end) when there is nothing more to play.
    @discardableResult
    public mutating func advance(userInitiated: Bool) -> TrackID? {
        guard let p = position else { return nil }
        if repeatMode == .one && !userInitiated { return current }
        if p + 1 < order.count {
            position = p + 1
        } else if repeatMode != .off {
            position = 0
        } else {
            return nil  // end of queue: stay on the last track
        }
        return current
    }

    /// Previous track (wrapping only with repeat all). The player decides whether "previous" should
    /// restart the current track instead (after a few seconds of playback).
    @discardableResult
    public mutating func back() -> TrackID? {
        guard let p = position else { return nil }
        if p > 0 { position = p - 1 } else if repeatMode == .all, !order.isEmpty { position = order.count - 1 }
        return current
    }

    /// Jumps to a track already in the queue (e.g. tapped in Up Next).
    public mutating func jump(toUpNextIndex index: Int) {
        guard let p = position, p + 1 + index < order.count else { return }
        position = p + 1 + index
    }

    /// Inserts tracks to play right after the current one.
    public mutating func playNext(_ tracks: [TrackID]) {
        guard !tracks.isEmpty else { return }
        let firstNew = items.count
        items += tracks
        let newIndices = Array(firstNew..<items.count)
        let at = position.map { $0 + 1 } ?? 0
        order.insert(contentsOf: newIndices, at: at)
        if position == nil { position = 0 }
    }

    /// Adds tracks at the end of the queue.
    public mutating func append(_ tracks: [TrackID]) {
        guard !tracks.isEmpty else { return }
        let firstNew = items.count
        items += tracks
        order += Array(firstNew..<items.count)
        if position == nil { position = 0 }
    }

    /// Removes the track at `index` in Up Next.
    public mutating func removeFromUpNext(at index: Int) {
        guard let p = position, p + 1 + index < order.count else { return }
        order.remove(at: p + 1 + index)
    }

    public mutating func clear() {
        items = []
        order = []
        position = nil
    }
}
