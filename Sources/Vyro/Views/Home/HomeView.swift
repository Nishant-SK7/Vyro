import VyroDesignSystem
import VyroMediaLibrary
import VyroPersistence
import VyroPermissions
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: MediaLibraryService
    @EnvironmentObject private var permissionManager: FolderPermissionManager

    private var continueWatchingItems: [(MediaItem, PlaybackStateRecord)] {
        appState.recentStates.compactMap { state in
            guard !state.hasBeenWatched, state.progress > 0.01 else { return nil }
            if let item = library.items.first(where: { $0.path == state.mediaPath }) {
                return (item, state)
            }
            return nil
        }
    }

    private var filteredRecentMedia: [MediaItem] {
        Array(library.sortedItems(category: .all, sort: appState.sortOption, query: appState.searchQuery).prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if permissionManager.allowedFolders.isEmpty {
                onboardingCard
            } else {
                // Continue Watching shelf (Infuse-style wide 16:9 cards with orange progress bar)
                if !continueWatchingItems.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(continueWatchingItems, id: \.0.id) { item, state in
                                MediaCardView(
                                    item: item,
                                    progress: state.progress,
                                    isWatched: state.hasBeenWatched,
                                    cardWidth: 310
                                )
                            }
                        }
                    }
                } else if !filteredRecentMedia.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(filteredRecentMedia.prefix(4)) { item in
                                let state = appState.recentStates.first { $0.mediaPath == item.path }
                                MediaCardView(
                                    item: item,
                                    progress: state?.progress ?? 0,
                                    isWatched: state?.hasBeenWatched ?? false,
                                    cardWidth: 310
                                )
                            }
                        }
                    }
                }
            }

            // Favourites vibrant gradient tile shelf
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Favourites")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("See All") {
                        appState.selectedDestination = .library(.all)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VyroTheme.accent)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        favouriteTile(title: "Library", icon: "play.rectangle.on.rectangle.fill", gradient: VyroTheme.libraryGradient, destination: .library(.all))
                        favouriteTile(title: "Films", icon: "film.fill", gradient: VyroTheme.filmsGradient, destination: .library(.films))
                        favouriteTile(title: "TV Shows", icon: "tv.fill", gradient: VyroTheme.tvShowsGradient, destination: .library(.tvShows))
                        favouriteTile(title: "Anime", icon: "sparkles.tv.fill", gradient: VyroTheme.animeGradient, destination: .library(.anime))
                        favouriteTile(title: "Other", icon: "doc.richtext.fill", gradient: VyroTheme.otherGradient, destination: .library(.other))
                    }
                }
            }

            // Recently Added shelf
            if !filteredRecentMedia.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Recently Added")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 18)], spacing: 20) {
                        ForEach(filteredRecentMedia) { item in
                            let state = appState.recentStates.first { $0.mediaPath == item.path }
                            MediaCardView(
                                item: item,
                                progress: state?.progress ?? 0,
                                isWatched: state?.hasBeenWatched ?? false,
                                cardWidth: nil
                            )
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var onboardingCard: some View {
        HStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(VyroTheme.libraryGradient)
                    .frame(width: 78, height: 78)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Vyro")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                Text("Vyro only sees videos inside folders you explicitly allow (read-only). Choose your movies, shows, or anime folder to populate Home.")
                    .font(.system(size: 13))
                    .foregroundStyle(VyroTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button {
                        _ = permissionManager.promptAndGrantFolder()
                    } label: {
                        Label("Choose Allowed Folder…", systemImage: "folder.badge.plus")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(VyroTheme.accent)

                    Button("Open Stream URL…") {
                        appState.showOpenURLSheet = true
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VyroTheme.surfaceElevated)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(VyroTheme.borderSubtle, lineWidth: 1))
        )
    }

    private func favouriteTile(
        title: String,
        icon: String,
        gradient: LinearGradient,
        destination: SidebarDestination
    ) -> some View {
        Button {
            appState.selectedDestination = destination
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(gradient)
                        .frame(width: 178, height: 102)
                    Image(systemName: icon)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .shadow(color: .black.opacity(0.32), radius: 10, x: 0, y: 5)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }
}
