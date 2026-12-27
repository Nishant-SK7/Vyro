import VyroDesignSystem
import VyroMediaLibrary
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: MediaLibraryService
    @State var selectedCategory: MediaCategory

    private var filteredItems: [MediaItem] {
        library.sortedItems(category: selectedCategory, sort: appState.sortOption, query: appState.searchQuery)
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
                Text("\(filteredItems.count) items")
                    .font(.system(size: 12))
                    .foregroundStyle(VyroTheme.textTertiary)
            }

            if filteredItems.isEmpty {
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 18)], spacing: 22) {
                    ForEach(filteredItems) { item in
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
