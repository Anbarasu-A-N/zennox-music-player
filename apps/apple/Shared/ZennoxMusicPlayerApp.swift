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

/// Controls menu (and iPad keyboard shortcuts), mirroring Apple Music. Items are never disabled:
/// macOS builds this menu from state at launch and may not refresh it, so a disabled item could stay
/// greyed out after playback starts. With nothing playing they simply do nothing. Play/Pause has
/// no Space shortcut because a menu shortcut would swallow spaces typed in the search field.
struct PlaybackCommands: Commands {
    let player: PlayerModel?

    var body: some Commands {
        CommandMenu("Controls") {
            Button("Play / Pause") { player?.togglePlayPause() }
            Button("Next") { player?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous") { player?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Divider()
            Button("Shuffle On / Off") { player?.toggleShuffle() }
            Button("Repeat: Off / All / One") { player?.cycleRepeat() }
        }
    }
}
