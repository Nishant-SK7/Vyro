import UniformTypeIdentifiers
import VyroDesignSystem
import VyroMediaLibrary
import SwiftUI

struct MainShellView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var library: MediaLibraryService
    @State private var isDropTargeted = false
    @State private var isSidebarCollapsed = false
    @State private var titleBarDoubleClickMonitor: Any?
    @State private var detailEscapeMonitor: Any?
    @State private var preFillFrame: NSRect?
    @State private var fillAnimator = WindowFrameAnimator()

    var body: some View {
        HStack(spacing: 0) {
            // Left Infuse-style translucent sidebar (collapses cleanly to icons-only rail)
            sidebar
                .frame(width: isSidebarCollapsed ? 68 : 232)
                .clipped()

            // Main content area (keeps Home mounted underneath for smooth push/pop sliding & preserved scroll)
            ZStack(alignment: .topTrailing) {
                VyroTheme.canvas
                    .ignoresSafeArea()

                let showingDetail = appState.selectedDetailEntry != nil

                Group {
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
                        .padding(.top, 56)
                        .padding(.bottom, 32)
                        .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 48, left: 0, bottom: 14, right: 3)))
                    }

                    // Fixed edge-to-edge Liquid Glass top bar so banners blur cleanly underneath on scroll.
                    topToolbar
                }
                .offset(x: showingDetail ? -56 : 0)
                .opacity(showingDetail ? 0.35 : 1.0)
                .allowsHitTesting(!showingDetail)
                .zIndex(0)

                if let detailEntry = appState.selectedDetailEntry {
                    MediaDetailView(entry: detailEntry)
                        .background(VyroTheme.canvas)
                        .shadow(color: .black.opacity(0.45), radius: 24, x: -8, y: 0)
                        .transition(
                            .move(edge: .trailing)
                                .combined(with: .opacity)
                        )
                        .zIndex(2)
                }
            }
            .clipped()
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .clipped()
        .background(VyroTheme.canvas)
        .onAppear {
            let applyChrome = {
                guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) ?? NSApp.keyWindow,
                      !window.styleMask.contains(.fullScreen),
                      let screen = window.screen ?? NSScreen.main else { return }
                VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: false)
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
                    window.setFrame(NSRect(origin: origin, size: frameSize), display: true, animate: false)
                }
                window.makeFirstResponder(nil)
            }
            applyChrome()
            DispatchQueue.main.async(execute: applyChrome)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if let window = NSApp.windows.first(where: { $0.canBecomeMain }) ?? NSApp.keyWindow,
                   !window.styleMask.contains(.fullScreen),
                   !appState.isPlayerPresented {
                    VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: false)
                }
            }
            installTitleBarDoubleClickMonitor()
            installDetailEscapeMonitor()
        }
        .onDisappear {
            fillAnimator.cancel()
            removeTitleBarDoubleClickMonitor()
            removeDetailEscapeMonitor()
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
        VStack(alignment: isSidebarCollapsed ? .center : .leading, spacing: 12) {
            Spacer().frame(height: 40)

            // Sidebar collapse toggle (left-aligned when expanded, centered on the icon rail when collapsed)
            HStack {
                if isSidebarCollapsed {
                    Spacer(minLength: 0)
                }
                Button {
                    withAnimation(glassSettings.animation(.spring(response: 0.26, dampingFraction: 0.88))) {
                        isSidebarCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(VyroTheme.textSecondary)
                        .frame(width: 30, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.001))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isSidebarCollapsed ? "Expand Sidebar" : "Collapse Sidebar to Icons")
                Spacer(minLength: 0)
            }
            .padding(.leading, isSidebarCollapsed ? 0 : 14)
            .padding(.trailing, isSidebarCollapsed ? 0 : 10)

            // Search capsule (collapses to icon button that expands sidebar)
            if isSidebarCollapsed {
                Button {
                    withAnimation(glassSettings.animation(.spring(response: 0.26, dampingFraction: 0.88))) {
                        isSidebarCollapsed = false
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(VyroTheme.textSecondary)
                        .frame(width: 38, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Search")
            } else {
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
                .transition(.opacity)
            }

            // Scrollable navigation + bottom utility footer so short windows never clip sidebar buttons
            GeometryReader { geo in
                ScrollView(.vertical) {
                    VStack(alignment: isSidebarCollapsed ? .center : .leading, spacing: 14) {
                        // Primary navigation items
                        VStack(spacing: 4) {
                            sidebarItem("Home", icon: "play.square.fill", destination: .home)
                            sidebarItem("Library", icon: "square.stack.fill", destination: .library(.all))
                            sidebarItem("Files", icon: "folder", destination: .files)
                            sidebarItem("Playlists", icon: "list.bullet.rectangle", destination: .playlists)
                            sidebarItem("Network", icon: "globe", destination: .network)
                        }
                        .padding(.horizontal, isSidebarCollapsed ? 0 : 10)

                        Spacer(minLength: 12)

                        // Bottom utility actions (clean open-source footer)
                        VStack(alignment: isSidebarCollapsed ? .center : .leading, spacing: 6) {
                            Button {
                                appState.showOpenURLSheet = true
                            } label: {
                                HStack(spacing: isSidebarCollapsed ? 0 : 10) {
                                    Image(systemName: "link")
                                        .font(.system(size: 13))
                                        .foregroundStyle(VyroTheme.accent)
                                        .frame(width: 20)
                                    if !isSidebarCollapsed {
                                        Text("Open URL…")
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(VyroTheme.textSecondary)
                                        Spacer()
                                    }
                                }
                                .padding(.horizontal, isSidebarCollapsed ? 0 : 12)
                                .frame(maxWidth: isSidebarCollapsed ? 40 : .infinity, minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(isSidebarCollapsed ? "Open URL…" : "")

                            Button {
                                (NSApp.delegate as? VyroAppDelegate)?.openSettingsWindow()
                            } label: {
                                HStack(spacing: isSidebarCollapsed ? 0 : 10) {
                                    Image(systemName: "gearshape")
                                        .font(.system(size: 13))
                                        .foregroundStyle(VyroTheme.textSecondary)
                                        .frame(width: 20)
                                    if !isSidebarCollapsed {
                                        Text("Settings")
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(VyroTheme.textSecondary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(VyroTheme.textTertiary)
                                    }
                                }
                                .padding(.horizontal, isSidebarCollapsed ? 0 : 12)
                                .frame(maxWidth: isSidebarCollapsed ? 40 : .infinity, minHeight: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.white.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                            .help(isSidebarCollapsed ? "Settings" : "")
                        }
                        .padding(.horizontal, isSidebarCollapsed ? 0 : 12)
                        .padding(.bottom, 16)
                    }
                    .frame(width: geo.size.width)
                    .frame(minHeight: geo.size.height, alignment: .top)
                    .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 4, left: 0, bottom: 10, right: 2)))
                }
            }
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
            HStack(spacing: isSidebarCollapsed ? 0 : 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VyroTheme.accent)
                    .frame(width: 20)
                if !isSidebarCollapsed {
                    Text(title)
                        .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.5) : Color.white.opacity(0.25))
                }
            }
            .padding(.horizontal, isSidebarCollapsed ? 0 : 12)
            .frame(maxWidth: isSidebarCollapsed ? 40 : .infinity, minHeight: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSidebarCollapsed ? title : "")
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
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .vyroGlass(glassSettings, cornerRadius: 15, tintOpacity: 0.35)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background {
            ZStack {
                if glassSettings.isEnabled {
                    if #available(macOS 26.0, *) {
                        Rectangle()
                            .fill(VyroTheme.canvas.opacity(0.42))
                            .glassEffect(.regular.tint(VyroTheme.canvas.opacity(0.32)), in: Rectangle())
                    } else {
                        VisualEffectBackdrop(material: .headerView, blendingMode: .withinWindow)
                            .overlay(VyroTheme.canvas.opacity(0.42))
                    }
                } else {
                    VyroTheme.canvas.opacity(0.96)
                }
                HomeTitleBarDragArea()
                    .padding(.top, -2)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
        }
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

    private func installTitleBarDoubleClickMonitor() {
        removeTitleBarDoubleClickMonitor()
        titleBarDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard !appState.isPlayerPresented,
                  event.clickCount == 2,
                  let window = event.window,
                  window.canBecomeMain,
                  !window.styleMask.contains(.fullScreen),
                  window.attachedSheet == nil else {
                return event
            }
            let p = event.locationInWindow
            let w = window.frame.width
            let h = window.frame.height
            let inTopBar = p.y >= h - 52 && p.y <= h
            let onTrafficLights = p.x < 76
            let onToolbarPill = p.x > w - 122 && p.y < h - 6
            guard inTopBar && !onTrafficLights && !onToolbarPill else {
                return event
            }
            DispatchQueue.main.async {
                toggleWindowFill(window)
            }
            return nil
        }
    }

    private func removeTitleBarDoubleClickMonitor() {
        if let monitor = titleBarDoubleClickMonitor {
            NSEvent.removeMonitor(monitor)
            titleBarDoubleClickMonitor = nil
        }
    }

    private func installDetailEscapeMonitor() {
        removeDetailEscapeMonitor()
        detailEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !appState.isPlayerPresented,
                  appState.selectedDetailEntry != nil,
                  event.keyCode == 53 else { // Escape
                return event
            }
            let keyWindow = event.window ?? NSApp.keyWindow
            if let keyWindow, keyWindow.attachedSheet != nil || keyWindow.isSheet {
                return event
            }
            if keyWindow?.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" {
                return event
            }
            // If the user is actively typing a search query, first Esc clears focus instead of leaving detail view.
            if let responder = keyWindow?.firstResponder,
               (responder is NSTextView || responder is NSTextField),
               !appState.searchQuery.isEmpty {
                keyWindow?.makeFirstResponder(nil)
                return nil
            }
            keyWindow?.makeFirstResponder(nil)
            DispatchQueue.main.async {
                appState.closeDetail()
            }
            return nil
        }
    }

    private func removeDetailEscapeMonitor() {
        if let monitor = detailEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            detailEscapeMonitor = nil
        }
    }

    private func toggleWindowFill(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let isFilled = window.frame.width >= visible.width - 8 &&
                       window.frame.height >= visible.height - 8
        window.resizeIncrements = NSSize(width: 1, height: 1)
        window.styleMask.insert(.resizable)
        let target: NSRect
        if isFilled, let saved = preFillFrame,
           NSScreen.screens.contains(where: { $0.frame.intersects(saved) }) {
            preFillFrame = nil
            target = saved
        } else {
            if !isFilled {
                preFillFrame = window.frame
            }
            target = visible
        }
        NSLog("Vyro/Home: toggleFill isFilled=%d %@ -> %@",
              isFilled ? 1 : 0,
              NSStringFromRect(window.frame),
              NSStringFromRect(target))
        fillAnimator.animate(window: window, to: target, duration: 0.28, label: "Home")
    }
}

/// Transparent spacer backing the toolbar area; native `.windowStyle(.titleBar)` owns
/// cross-monitor dragging directly via AppKit's NSTitlebarContainerView (matches Finder/Helium).
final class HomeTitleBarDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
}

struct HomeTitleBarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> HomeTitleBarDragNSView {
        HomeTitleBarDragNSView()
    }

    func updateNSView(_ nsView: HomeTitleBarDragNSView, context: Context) {}
}
