#if canImport(SwiftUI)
import SwiftUI
import ZennoxCore

struct TrackListView: View {
    let model: AppModel
    let title: String
    let tracks: [TrackRow]
    var emptyTitle = "Nothing here yet"
    var emptyMessage = "Add a folder of music to get started."
    var showsSort = false

    var body: some View {
        Group {
            if tracks.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: "music.note.list", description: Text(emptyMessage))
            } else {
                List(tracks, id: \.id) { track in
                    TrackRowView(track: track, isCurrent: isCurrent(track)) { model.toggleFavorite(track) }
                        .contentShape(Rectangle())
                        #if os(macOS)
                        .onTapGesture(count: 2) { play(track) }
                        #else
                        .onTapGesture { play(track) }
                        #endif
                        .contextMenu {
                            Button { play(track) } label: { Label("Play", systemImage: "play") }
                            #if canImport(AVFoundation)
                            Button { model.player.playNext([track]) } label: { Label("Play Next", systemImage: "text.insert") }
                            Button { model.player.addToQueue([track]) } label: { Label("Add to Queue", systemImage: "text.append") }
                            #endif
                            Button { model.toggleFavorite(track) } label: {
                                Label(track.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                                      systemImage: track.isFavorite ? "heart.slash" : "heart")
                            }
                        }
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            if showsSort {
                ToolbarItem {
                    Menu {
                        Picker("Sort by", selection: Binding(get: { model.sort }, set: { model.setSort($0) })) {
                            Text("Title").tag(TrackSort.title)
                            Text("Artist").tag(TrackSort.artist)
                            Text("Album").tag(TrackSort.album)
                            Text("Recently Added").tag(TrackSort.recentlyAdded)
                            Text("Duration").tag(TrackSort.duration)
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
        }
    }
}

extension TrackListView {
    func play(_ track: TrackRow) {
        #if canImport(AVFoundation)
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        model.player.play(tracks, startAt: index)
        #endif
    }

    func isCurrent(_ track: TrackRow) -> Bool {
        #if canImport(AVFoundation)
        return model.player.current?.id == track.id
        #else
        return false
        #endif
    }
}

struct AlbumsView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.albums.isEmpty {
                ContentUnavailableView("No albums yet", systemImage: "square.stack", description: Text("Albums appear when songs have album tags."))
            } else {
                List(model.albums, id: \.self) { album in
                    NavigationLink {
                        TrackListView(model: model, title: album.title, tracks: model.tracks(inAlbum: album))
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkPlaceholder(size: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title).lineLimit(1)
                                Text(album.artist.isEmpty ? "Unknown artist" : album.artist)
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if album.hasLossless { QualityBadge(codec: .flac) }
                            Text("\(album.trackCount)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Albums")
    }
}

struct ArtistsView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.artists.isEmpty {
                ContentUnavailableView("No artists yet", systemImage: "music.mic", description: Text("Artists appear when songs have artist tags."))
            } else {
                List(model.artists, id: \.self) { artist in
                    NavigationLink {
                        TrackListView(model: model, title: artist.name, tracks: model.tracks(byArtist: artist))
                    } label: {
                        HStack {
                            Text(artist.name).lineLimit(1)
                            Spacer()
                            Text(artist.albumCount == 1 ? "1 album" : "\(artist.albumCount) albums")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Artists")
    }
}

struct FoldersView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.folders.isEmpty {
                ContentUnavailableView("No folders yet", systemImage: "folder", description: Text("Add a folder of music in Sources."))
            } else {
                List(model.folders, id: \.self) { folder in
                    NavigationLink {
                        TrackListView(model: model, title: (folder.path as NSString).lastPathComponent, tracks: model.tracks(inFolder: folder))
                    } label: {
                        HStack {
                            Label((folder.path as NSString).lastPathComponent, systemImage: "folder")
                            Spacer()
                            Text("\(folder.trackCount)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help(folder.path)
                    }
                }
            }
        }
        .navigationTitle("Folders")
    }
}

#if canImport(AuthenticationServices) && canImport(Network)
struct DriveSection: View {
    let drive: DriveController
    @State private var confirmDisconnect = false

    var body: some View {
        Section {
            switch drive.status {
            case .notConfigured:
                Label("Google Drive isn’t set up in this build.", systemImage: "icloud.slash")
                    .foregroundStyle(.secondary)
            case .disconnected:
                Button { drive.pickSongs() } label: { Label("Connect Google Drive…", systemImage: "icloud") }
                    .disabled(drive.isWorking)
            case .connected(let account):
                Label(account, systemImage: "person.crop.circle")
                Button { drive.pickSongs() } label: { Label("Add Songs from Drive…", systemImage: "plus") }
                    .disabled(drive.isWorking)
                Button { drive.refresh() } label: { Label("Check for Changes", systemImage: "arrow.clockwise") }
                    .disabled(drive.isWorking)
                Button(role: .destructive) { confirmDisconnect = true } label: {
                    Label("Disconnect…", systemImage: "xmark.circle")
                }
                .disabled(drive.isWorking)
            case .needsSignIn(let account):
                Label("\(account): sign-in expired", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(ZennoxTheme.warning)
                Button { drive.pickSongs() } label: { Label("Sign In Again…", systemImage: "person.badge.key") }
                    .disabled(drive.isWorking)
                Button(role: .destructive) { confirmDisconnect = true } label: { Label("Disconnect…", systemImage: "xmark.circle") }
            }
            if drive.isWorking {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(drive.message ?? "Working…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { drive.cancelSignIn() }.buttonStyle(.borderless)
                }
            } else if let message = drive.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Google Drive")
        } footer: {
            Text("Zennox can open only the songs you pick in Google’s picker. Open a folder there and Shift- or ⌘-click to pick many songs. Songs play from a local copy that Zennox downloads; nothing is ever uploaded, changed or deleted in your Drive.")
        }
        .confirmationDialog("Disconnect Google Drive?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { drive.disconnect() }
        } message: {
            Text("Zennox’s access is revoked and your Drive songs leave the library, with their favorites and playlist entries. Your files in Drive are not touched.")
        }
        .alert("Google Drive", isPresented: Binding(get: { drive.errorMessage != nil }, set: { if !$0 { drive.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(drive.errorMessage ?? "")
        }
    }
}
#endif

struct SourcesView: View {
    let model: AppModel
    let onAddFolder: () -> Void
    @State private var pendingRemoval: LibraryRoot?

    var body: some View {
        List {
            Section {
                ForEach(model.roots, id: \.id) { root in
                    HStack {
                        Label((root.displayPath as NSString).lastPathComponent, systemImage: "folder")
                        Spacer()
                        if root.status == .inaccessible {
                            Label("Not accessible", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(ZennoxTheme.warning)
                        }
                    }
                    .help(root.displayPath)
                    .contextMenu {
                        Button("Remove from Library", role: .destructive) { pendingRemoval = root }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { pendingRemoval = root }
                    }
                }
                Button(action: onAddFolder) { Label("Add Folder…", systemImage: "plus") }
            } header: {
                Text("On this device")
            } footer: {
                Text("Zennox reads only the folders you add. Removing a folder removes it from the library; your files are never changed or deleted.")
            }
            #if canImport(AuthenticationServices) && canImport(Network)
            DriveSection(drive: model.drive)
            #endif
        }
        .navigationTitle("Sources")
        .confirmationDialog("Remove this folder from the library?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { root in
            Button("Remove from Library", role: .destructive) { model.remove(root) }
        } message: { _ in
            Text("Its songs leave the library, along with their favorites and playlist entries. The files stay where they are.")
        }
    }
}
#endif
