import SwiftUI
import VyroDesignSystem
import VyroMediaLibrary
import VyroPersistence

struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: MediaLibraryService
    @EnvironmentObject private var metadataService: MetadataService
    @State var selectedCategory: MediaCategory

    private var statesByPath: [String: PlaybackStateRecord] {
        Dictionary(uniqueKeysWithValues: appState.recentStates.map { ($0.mediaPath, $0) })
    }

    private var filteredEntries: [LibraryEntry] {
        appState.groupedEntries(category: selectedCategory, sort: appState.sortOption, query: appState.searchQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Category filter pills
            HStack(spacing: 8) {
                ForEach(MediaCategory.allCases) { category in
                    let active = selectedCategory == category
                    Button {
                        withAnimation(appState.glassSettings.animation(VyroTheme.snappySpring)) {
                            selectedCategory = category
                        }
                    } label: {
                        Text(category.rawValue)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(active ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(active ? VyroTheme.accent : Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(filteredEntries.count) titles")
                    .font(.system(size: 12))
                    .foregroundStyle(VyroTheme.textTertiary)
            }

            if filteredEntries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 38))
                        .foregroundStyle(VyroTheme.textTertiary)
                    Text(appState.permissionManager.allowedFolders.isEmpty
                         ? "No allowed folders yet. Add a folder in Files to see videos."
                         : "No matching videos found in this category.")
                        .font(.callout)
                        .foregroundStyle(VyroTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 190), spacing: 18)], spacing: 22) {
                    ForEach(filteredEntries) { entry in
                        EntryPosterCardView(
                            entry: entry,
                            statesByPath: statesByPath,
                            cardWidth: nil
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
