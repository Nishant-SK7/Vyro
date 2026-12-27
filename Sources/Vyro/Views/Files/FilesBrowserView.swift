import VyroDesignSystem
import VyroMediaLibrary
import VyroPermissions
import SwiftUI

struct FilesBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var permissionManager: FolderPermissionManager
    @EnvironmentObject private var library: MediaLibraryService
    @State private var currentFolderURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                if let current = currentFolderURL {
                    Button {
                        let parent = current.deletingLastPathComponent()
                        if permissionManager.hasFolderAccess(to: parent) {
                            currentFolderURL = parent
                        } else {
                            currentFolderURL = nil
                        }
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)

                    Text(current.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(VyroTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    Button("Browse Parent (Requires Permission)") {
                        let parent = current.deletingLastPathComponent()
                        if permissionManager.hasFolderAccess(to: parent) {
                            currentFolderURL = parent
                        } else {
                            permissionManager.requestPermissionPrompt(
                                for: parent,
                                reason: "This folder is outside your currently allowed folders. Grant read-only access to browse it."
                            )
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(VyroTheme.accent)
                }

                Spacer()

                Button {
                    _ = permissionManager.promptAndGrantFolder()
                } label: {
                    Label("Add Allowed Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
            }

            if let current = currentFolderURL {
                folderContentsView(for: current)
            } else {
                allowedRootsView
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var allowedRootsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if permissionManager.allowedFolders.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "lock.folder.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(VyroTheme.accent)
                    Text("No Allowed Folders Yet")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Vyro enforces strict read-only folder access. Grant a folder to browse and play videos inside it.")
                        .font(.callout)
                        .foregroundStyle(VyroTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 64)
            } else {
                ForEach(permissionManager.allowedFolders) { folder in
                    HStack(spacing: 14) {
                        Image(systemName: folder.isAvailable ? "folder.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(folder.isAvailable ? VyroTheme.accent : .yellow)
                            .frame(width: 40, height: 40)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(folder.displayName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("READ-ONLY")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(VyroTheme.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(VyroTheme.accent.opacity(0.18)))
                            }
                            Text(folder.canonicalPath)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(VyroTheme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if folder.isAvailable && !folder.needsReauthorization {
                            Button("Open") {
                                currentFolderURL = URL(fileURLWithPath: folder.canonicalPath, isDirectory: true)
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button("Re-authorize…") {
                                _ = permissionManager.promptAndGrantFolder(
                                    startingAt: URL(fileURLWithPath: folder.canonicalPath)
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(VyroTheme.accent)
                        }
                        Button(role: .destructive) {
                            permissionManager.revokeFolder(id: folder.id)
                            if currentFolderURL?.path.hasPrefix(folder.canonicalPath) == true {
                                currentFolderURL = nil
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Revoke folder access")
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(VyroTheme.surfaceElevated)
                    )
                }
            }
        }
    }

    private func folderContentsView(for folderURL: URL) -> some View {
        let contents = library.children(of: folderURL)
        return VStack(alignment: .leading, spacing: 18) {
            if !contents.folders.isEmpty {
                Text("Subfolders")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VyroTheme.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 14)], spacing: 12) {
                    ForEach(contents.folders, id: \.path) { sub in
                        Button {
                            if permissionManager.hasFolderAccess(to: sub) {
                                currentFolderURL = sub
                            } else {
                                permissionManager.requestPermissionPrompt(for: sub)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(VyroTheme.accent)
                                Text(sub.lastPathComponent)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10).fill(VyroTheme.surfaceElevated))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !contents.videos.isEmpty {
                Text("Videos")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VyroTheme.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 18)], spacing: 20) {
                    ForEach(contents.videos) { item in
                        let state = appState.recentStates.first { $0.mediaPath == item.path }
                        MediaCardView(
                            item: item,
                            progress: state?.progress ?? 0,
                            isWatched: state?.hasBeenWatched ?? false,
                            cardWidth: nil
                        )
                    }
                }
            } else if contents.folders.isEmpty {
                Text("No supported videos in this folder.")
                    .foregroundStyle(VyroTheme.textTertiary)
                    .padding(.vertical, 40)
            }
        }
    }
}
