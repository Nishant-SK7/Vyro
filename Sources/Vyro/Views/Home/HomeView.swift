import SwiftUI
import VyroDesignSystem
import VyroMediaLibrary
import VyroPermissions
import VyroPersistence

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: MediaLibraryService
    @EnvironmentObject private var metadataService: MetadataService
    @EnvironmentObject private var permissionManager: FolderPermissionManager

    private var statesByPath: [String: PlaybackStateRecord] {
        Dictionary(uniqueKeysWithValues: appState.recentStates.map { ($0.mediaPath, $0) })
    }

    private var allGroupedEntries: [LibraryEntry] {
        appState.groupedEntries(category: .all, sort: appState.sortOption, query: appState.searchQuery)
    }

    private var upNextEntries: [LibraryEntry] {
        // Keep in-progress items pinned first (most recently played), then show the rest of the scanned library
        // so movies and series always stay visible on the top banner shelf.
        let inProgress = allGroupedEntries
            .filter { entry in
                entry.orderedMediaItems.contains { pathItem in
                    guard let st = statesByPath[pathItem.path] else { return false }
                    return !st.hasBeenWatched && st.progress > 0.01
                }
            }
            .sorted { lhs, rhs in
                let lt = lhs.orderedMediaItems.compactMap { statesByPath[$0.path]?.updatedAt }.max() ?? .distantPast
                let rt = rhs.orderedMediaItems.compactMap { statesByPath[$0.path]?.updatedAt }.max() ?? .distantPast
                return lt > rt
            }

        let inProgressIDs = Set(inProgress.map(\.id))
        let remaining = allGroupedEntries.filter { !inProgressIDs.contains($0.id) }
        return Array((inProgress + remaining).prefix(12))
    }

    private var posterEntries: [LibraryEntry] {
        Array(allGroupedEntries.prefix(16))
    }

    private var recentlyAddedEntries: [LibraryEntry] {
        Array(appState.groupedEntries(category: .all, sort: .dateAddedDesc, query: appState.searchQuery).prefix(16))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if permissionManager.allowedFolders.isEmpty {
                onboardingCard
            } else if !upNextEntries.isEmpty {
                // Continue Watching / Up Next shelf (Infuse-style wide 16:9 cards with cached backdrop)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(upNextEntries) { entry in
                            EntryBannerCardView(
                                entry: entry,
                                statesByPath: statesByPath,
                                cardWidth: 320
                            )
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

            // Infuse-style Picks / Posters shelf (2:3 vertical posters, grouped series)
            if !posterEntries.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Picks of the Day")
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
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(posterEntries) { entry in
                                EntryPosterCardView(
                                    entry: entry,
                                    statesByPath: statesByPath,
                                    cardWidth: 152
                                )
                            }
                        }
                    }
                }
            }

            // Recently Added shelf (grouped movies & series — never duplicates episodes!)
            if !recentlyAddedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Recently Added")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 190), spacing: 18)], spacing: 20) {
                        ForEach(recentlyAddedEntries) { entry in
                            EntryPosterCardView(
                                entry: entry,
                                statesByPath: statesByPath,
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
