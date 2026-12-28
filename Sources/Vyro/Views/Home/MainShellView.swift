import UniformTypeIdentifiers
import VyroDesignSystem
import VyroMediaLibrary
import SwiftUI

struct MainShellView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var library: MediaLibraryService
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            // Left Infuse-style translucent sidebar
            sidebar
                .frame(width: 232)

            // Main content area (switches cleanly to Infuse-style Detail View when an item is selected)
            ZStack(alignment: .topTrailing) {
                VyroTheme.canvas
                    .ignoresSafeArea()

                if let detailEntry = appState.selectedDetailEntry {
                    MediaDetailView(entry: detailEntry)
                        .transition(.opacity)
                } else {
                    ScrollView {
                        Group {
                            switch appState.selectedDestination {
                            case .home:
                                HomeView()
                            case .library(let category):
                                LibraryView(selectedCategory: category)
                            case .files:
                                FilesBrowserView()
                            case .playlists:
                                PlaylistsView()
                            case .network:
                                NetworkView()
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 54)
                        .padding(.bottom, 32)
                    }

                    // Top header bar with title + glass Sort/Refresh pill
                    topToolbar
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .background(VyroTheme.canvas)
        .onAppear {
            DispatchQueue.main.async {
                guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) ?? NSApp.keyWindow,
                      !window.styleMask.contains(.fullScreen),
                      let screen = window.screen ?? NSScreen.main else { return }
                let visible = screen.visibleFrame
                let w = min(1140, visible.width * 0.88)
                let h = min(720, visible.height * 0.88)
                let contentSize = window.contentLayoutRect.size
                if contentSize.width < 960 || contentSize.height < 620 {
                    let contentRect = NSRect(x: 0, y: 0, width: w.rounded(), height: h.rounded())
                    let frameSize = window.frameRect(forContentRect: contentRect).size
                    let origin = NSPoint(
                        x: visible.midX - frameSize.width / 2,
                        y: visible.midY - frameSize.height / 2
                    )
                    window.contentAspectRatio = .zero
                    window.setFrame(NSRect(origin: origin, size: frameSize), display: true, animate: false)
                }
            }
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(VyroTheme.accent)
                        Text("Drop to Play Video or Load Subtitle")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Opens this single file without granting folder access")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(32)
                    .vyroGlass(glassSettings, cornerRadius: 24, tintOpacity: 0.55)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(glassSettings.animation(VyroTheme.gentleFade), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    appState.openExternalFile(url: url, grantSingleFile: true)
                }
            }
            return true
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer().frame(height: 28)

            // Search capsule
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(VyroTheme.textTertiary)
                TextField("Search", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(VyroTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            )
            .padding(.horizontal, 14)

            // Primary navigation items
            VStack(spacing: 4) {
                sidebarItem("Home", icon: "play.square.fill", destination: .home)
                sidebarItem("Library", icon: "square.stack.fill", destination: .library(.all))
                sidebarItem("Files", icon: "folder", destination: .files)
                sidebarItem("Playlists", icon: "list.bullet.rectangle", destination: .playlists)
                sidebarItem("Network", icon: "globe", destination: .network)
            }
            .padding(.horizontal, 10)

            Spacer()

            // Bottom utility actions (clean open-source footer)
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    appState.showOpenURLSheet = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .font(.system(size: 13))
                            .foregroundStyle(VyroTheme.accent)
                            .frame(width: 18)
                        Text("Open URL…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(VyroTheme.textSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if #available(macOS 14.0, *) {
                    SettingsLink {
                        HStack(spacing: 10) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 13))
                                .foregroundStyle(VyroTheme.textSecondary)
                                .frame(width: 18)
                            Text("Settings")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(VyroTheme.textSecondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(VyroTheme.textTertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
        .background {
            if glassSettings.isEnabled {
                VisualEffectBackdrop(material: .sidebar, blendingMode: .behindWindow)
                    .overlay(Color(red: 0.11, green: 0.10, blue: 0.10).opacity(0.45))
            } else {
                VyroTheme.sidebarBase
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
        }
    }

    private func sidebarItem(_ title: String, icon: String, destination: SidebarDestination) -> some View {
        let isSelected = appState.selectedDestination == destination && appState.selectedDetailEntry == nil
        return Button {
            withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                appState.selectedDetailEntry = nil
                appState.selectedDestination = destination
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VyroTheme.accent)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.5) : Color.white.opacity(0.25))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var topToolbar: some View {
        HStack {
            Text(destinationTitle)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
            Spacer()

            // Top-right glass Sort + Refresh pill matching the reference screenshot
            HStack(spacing: 14) {
                Menu {
                    ForEach(MediaSortOption.allCases) { option in
                        Button {
                            appState.sortOption = option
                        } label: {
                            HStack {
                                Text(option.rawValue)
                                if appState.sortOption == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    library.rescan()
                    appState.reloadPersistenceLists()
                    appState.metadataService.enqueueSync(items: library.items)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(library.isScanning ? 360 : 0))
                        .animation(
                            library.isScanning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                            value: library.isScanning
                        )
                }
                .buttonStyle(.plain)
                .help("Rescan allowed folders")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .vyroGlass(glassSettings, cornerRadius: 18, tintOpacity: 0.35)
        }
        .padding(.horizontal, 28)
        .padding(.top, 14)
    }

    private var destinationTitle: String {
        switch appState.selectedDestination {
        case .home: return "Home"
        case .library(let cat): return cat == .all ? "Library" : cat.rawValue
        case .files: return "Files"
        case .playlists: return "Playlists"
        case .network: return "Network"
        }
    }
}
