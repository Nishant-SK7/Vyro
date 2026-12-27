import VyroDesignSystem
import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showCreateSheet = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Button {
                    showCreateSheet = true
                } label: {
                    Label("New Playlist", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)

                Button {
                    appState.importM3UPlaylist()
                } label: {
                    Label("Import M3U / M3U8…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                Spacer()
            }

            if appState.playlists.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 38))
                        .foregroundStyle(VyroTheme.textTertiary)
                    Text("No playlists yet. Create a custom playlist or import an M3U/M3U8 file.")
                        .foregroundStyle(VyroTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 16)], spacing: 16) {
                    ForEach(appState.playlists) { playlist in
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(playlist.isM3U ? VyroTheme.filmsGradient : VyroTheme.animeGradient)
                                    .frame(height: 112)
                                Image(systemName: playlist.isM3U ? "antenna.radiowaves.left.and.right" : "list.bullet.rectangle.portrait.fill")
                                    .font(.system(size: 34))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            Text(playlist.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(playlist.itemCount) item\(playlist.itemCount == 1 ? "" : "s")")
                                .font(.system(size: 11.5))
                                .foregroundStyle(VyroTheme.textTertiary)
                        }
                        .onTapGesture {
                            if let first = appState.database?.loadPlaylistItems(playlistId: playlist.id).first {
                                if first.filePath.contains("://") {
                                    appState.openStreamURL(first.filePath)
                                } else {
                                    appState.openExternalFile(url: URL(fileURLWithPath: first.filePath))
                                }
                            }
                        }
                        .contextMenu {
                            Button("Delete Playlist", role: .destructive) {
                                appState.deletePlaylist(id: playlist.id)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("New Playlist").font(.title3.weight(.semibold))
                TextField("Playlist name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { showCreateSheet = false }
                    Button("Create") {
                        appState.createPlaylist(name: newName)
                        newName = ""
                        showCreateSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(VyroTheme.accent)
                }
            }
            .padding(22)
            .frame(width: 360)
        }
    }
}
