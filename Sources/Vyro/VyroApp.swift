import AppKit
import VyroDesignSystem
import VyroPermissions
import SwiftUI

final class VyroAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor in
            appState?.openExternalFile(url: url, grantSingleFile: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct VyroApp: App {
    @NSApplicationDelegateAdaptor(VyroAppDelegate.self) private var delegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Vyro") {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.glassSettings)
                .environmentObject(appState.ambientSettings)
                .environmentObject(appState.permissionManager)
                .environmentObject(appState.libraryService)
                .environmentObject(appState.metadataService)
                .environmentObject(appState.mpv)
                .preferredColorScheme(.dark)
                .frame(minWidth: 360, minHeight: 220)
                .onAppear {
                    delegate.appState = appState
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Allowed Folder…") {
                    _ = appState.permissionManager.promptAndGrantFolder()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Open File…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.prompt = "Open"
                    if panel.runModal() == .OK, let url = panel.url {
                        appState.openExternalFile(url: url, grantSingleFile: true)
                    }
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Open Stream URL…") {
                    appState.showOpenURLSheet = true
                }
                .keyboardShortcut("u", modifiers: [.command])
            }

            CommandMenu("Playback") {
                Button(appState.mpv.isPaused ? "Play" : "Pause") {
                    appState.mpv.togglePlayPause()
                }

                Divider()

                Button("Speed Up (+0.1×)") {
                    appState.mpv.setSpeed(appState.mpv.speed + 0.1)
                }

                Button("Slow Down (-0.1×)") {
                    appState.mpv.setSpeed(appState.mpv.speed - 0.1)
                }

                Button("Reset Speed (1.0×)") {
                    appState.mpv.setSpeed(1.0)
                }

                Divider()

                Button("Subtitle Earlier (-50ms)") {
                    appState.mpv.adjustSubtitleDelay(by: -0.05)
                }

                Button("Subtitle Later (+50ms)") {
                    appState.mpv.adjustSubtitleDelay(by: 0.05)
                }

                Divider()

                Button("Add Bookmark") {
                    appState.addBookmark()
                }
                .keyboardShortcut("b", modifiers: [.command])

                Button("Take Snapshot") {
                    appState.mpv.takeSnapshot()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])

                Button(appState.mpv.isRecording ? "Stop Recording" : "Record Playback") {
                    appState.mpv.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Toggle A-B Loop") {
                    appState.mpv.toggleABLoop()
                }
            }

            CommandMenu("Ambient Mode") {
                ForEach(AmbientMode.allCases) { mode in
                    Button(mode.rawValue) {
                        appState.ambientSettings.mode = mode
                    }
                }
            }

            CommandMenu("Appearance") {
                Toggle("Enable Liquid Glass", isOn: Binding(
                    get: { appState.glassSettings.isEnabled },
                    set: { appState.glassSettings.isEnabled = $0 }
                ))
                Toggle("Smooth Animations", isOn: Binding(
                    get: { appState.glassSettings.smoothAnimations },
                    set: { appState.glassSettings.smoothAnimations = $0 }
                ))
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.glassSettings)
                .environmentObject(appState.ambientSettings)
                .environmentObject(appState.permissionManager)
                .environmentObject(appState.metadataService)
                .preferredColorScheme(.dark)
                .frame(width: 780, height: 560)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var permissionManager: FolderPermissionManager

    var body: some View {
        ZStack {
            if !appState.isPlayerPresented {
                MainShellView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                PlayerWindowView()
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            }
        }
        .animation(appState.glassSettings.animation(VyroTheme.standardSpring), value: appState.isPlayerPresented)
        .sheet(isPresented: $appState.showOpenURLSheet) {
            OpenURLSheet()
                .environmentObject(appState)
        }
        .sheet(item: $permissionManager.pendingPermissionRequest) { request in
            PermissionGateSheet(request: request)
                .environmentObject(permissionManager)
        }
    }
}

struct OpenURLSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open Stream URL")
                .font(.title3.weight(.semibold))
            Text("Supports HTTP/HTTPS, HLS, RTSP, RTMP, SMB, FTP, SFTP, and WebDAV URLs (plus yt-dlp links when installed).")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("https://example.com/video.m3u8", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    appState.openStreamURL(urlText)
                    dismiss()
                }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Play") {
                    appState.openStreamURL(urlText)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
                .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct PermissionGateSheet: View {
    let request: FolderPermissionManager.PermissionRequest
    @EnvironmentObject private var permissionManager: FolderPermissionManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(VyroTheme.accent)
                Text("Folder Permission Required")
                    .font(.title3.weight(.semibold))
            }
            Text(request.reason)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(request.targetURL.path)
                .font(.system(.caption, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            HStack {
                Spacer()
                Button("Not Now") {
                    permissionManager.pendingPermissionRequest = nil
                    dismiss()
                }
                Button("Grant Read-Only Access…") {
                    let target = request.targetURL
                    permissionManager.pendingPermissionRequest = nil
                    dismiss()
                    _ = permissionManager.promptAndGrantFolder(startingAt: target)
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
