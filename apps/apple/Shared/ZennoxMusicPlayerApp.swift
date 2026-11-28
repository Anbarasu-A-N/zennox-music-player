import SwiftUI
import ZennoxUI

@main
struct ZennoxMusicPlayerApp: App {
    @State private var model: AppModel?
    @State private var startupError: String?

    init() {
        do {
            _model = State(initialValue: try AppModel())
        } catch {
            _startupError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    RootView(model: model)
                } else {
                    ContentUnavailableView("Zennox couldn’t open its library", systemImage: "exclamationmark.triangle",
                                           description: Text(startupError ?? "Unknown error"))
                }
            }
            #if os(macOS)
            .frame(minWidth: 720, minHeight: 480)
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1040, height: 700)
        #endif
        .commands { PlaybackCommands(player: model?.player) }
    }
}

/// Controls menu (and iPad keyboard shortcuts), mirroring Apple Music. Play/Pause has no Space
/// shortcut because a menu shortcut would swallow spaces typed in the search field; the media
/// keys and Control Center handle play/pause.
struct PlaybackCommands: Commands {
    let player: PlayerModel?

    var body: some Commands {
        CommandMenu("Controls") {
            Button(player?.isPlaying == true ? "Pause" : "Play") { player?.togglePlayPause() }
                .disabled(player?.current == nil)
            Button("Next") { player?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(player?.current == nil)
            Button("Previous") { player?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(player?.current == nil)
            Divider()
            Button(player?.queue.isShuffled == true ? "Turn Shuffle Off" : "Turn Shuffle On") { player?.toggleShuffle() }
            Button("Repeat: \(player?.queue.repeatMode.rawValue.capitalized ?? "Off")") { player?.cycleRepeat() }
        }
    }
}
