#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import ZennoxCore

/// Mini-player (DESIGN.md §4): artwork, title, transport, scrubber and honest quality info
/// (source format vs. what the output device runs at).
struct PlayerBar: View {
    let player: PlayerModel
    @State private var scrubbing: Double?

    var body: some View {
        if let track = player.current {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    ArtworkPlaceholder(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.headline).lineLimit(1)
                        Text([track.artist, track.album].compactMap { $0 }.joined(separator: " — "))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    controls
                }
                if let progress = player.bufferingProgress {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                        ProgressView(value: progress)
                        Text("Downloading from Google Drive… \(Int(progress * 100))%")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                HStack(spacing: 8) {
                    Text(QualityFormatter.duration(ms: Int64((scrubbing ?? player.position) * 1000)))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Slider(value: Binding(get: { scrubbing ?? player.position }, set: { scrubbing = $0 }),
                           in: 0...max(player.duration, 1),
                           onEditingChanged: { editing in
                               if !editing, let target = scrubbing {
                                   player.seek(to: target)
                                   scrubbing = nil
                               }
                           })
                    .accessibilityLabel("Playback position")
                    Text("-" + QualityFormatter.duration(ms: Int64(max(0, player.duration - (scrubbing ?? player.position)) * 1000)))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                }
                Text(qualityLine(track))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
            .alert("Playback", isPresented: Binding(get: { player.message != nil }, set: { if !$0 { player.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(player.message ?? "")
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle").foregroundStyle(player.queue.isShuffled ? ZennoxTheme.accent : Color.secondary)
            }
            .accessibilityLabel(player.queue.isShuffled ? "Shuffle on" : "Shuffle off")
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .accessibilityLabel("Previous")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(ZennoxTheme.accent)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .accessibilityLabel("Next")
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.queue.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.queue.repeatMode == .off ? Color.secondary : ZennoxTheme.accent)
            }
            .accessibilityLabel("Repeat \(player.queue.repeatMode.rawValue)")
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    private func qualityLine(_ track: TrackRow) -> String {
        var line = QualityFormatter.summary(codec: track.codec, bitDepth: track.bitDepth, sampleRate: track.sampleRate, channels: nil)
        if player.outputSampleRate > 0 {
            line += "  →  Output \(QualityFormatter.kilohertzText(player.outputSampleRate))"
        }
        if player.rate != 1 { line += "  ·  \(String(format: "%.2g", player.rate))×" }
        return line
    }
}
#endif
