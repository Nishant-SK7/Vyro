import VyroDesignSystem
import VyroPersistence
import SwiftUI

struct NetworkView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showAddSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Share…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)

                Button {
                    appState.showOpenURLSheet = true
                } label: {
                    Label("Open Stream URL…", systemImage: "link")
                }
                .buttonStyle(.bordered)
                Spacer()
            }

            if appState.networkConnections.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "network")
                        .font(.system(size: 38))
                        .foregroundStyle(VyroTheme.textTertiary)
                    Text("No saved network shares yet. Add SMB, FTP, WebDAV, or SFTP servers — passwords are stored securely in macOS Keychain.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(VyroTheme.textSecondary)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
            } else {
                VStack(spacing: 10) {
                    ForEach(appState.networkConnections) { conn in
                        HStack(spacing: 14) {
                            Image(systemName: "externaldrive.connected.to.line.below.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(VyroTheme.accent)
                                .frame(width: 38, height: 38)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conn.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("\(conn.protocolType.rawValue) • \(conn.host):\(conn.port)\(conn.path)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(VyroTheme.textTertiary)
                            }
                            Spacer()
                            Button("Connect") {
                                appState.openNetworkConnection(conn)
                            }
                            .buttonStyle(.bordered)
                            Button(role: .destructive) {
                                appState.deleteNetworkConnection(id: conn.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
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
        .sheet(isPresented: $showAddSheet) {
            AddNetworkConnectionSheet()
                .environmentObject(appState)
        }
    }
}

private struct AddNetworkConnectionSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var proto: NetworkConnectionRecord.ProtocolType = .smb
    @State private var host = ""
    @State private var port = "445"
    @State private var path = "/"
    @State private var username = ""
    @State private var password = ""
    @State private var useHTTPS = false
    @State private var isAnonymous = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Network Share")
                .font(.title3.weight(.semibold))
            TextField("Display name", text: $name)
                .textFieldStyle(.roundedBorder)
            Picker("Protocol", selection: $proto) {
                ForEach(NetworkConnectionRecord.ProtocolType.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: proto) { _, newValue in
                switch newValue {
                case .smb: port = "445"
                case .ftp: port = "21"
                case .sftp: port = "22"
                case .webdav: port = useHTTPS ? "443" : "80"
                }
            }
            HStack {
                TextField("Host / IP", text: $host).textFieldStyle(.roundedBorder)
                TextField("Port", text: $port).textFieldStyle(.roundedBorder).frame(width: 80)
            }
            TextField("Path (e.g. /Movies)", text: $path).textFieldStyle(.roundedBorder)
            if proto == .webdav {
                Toggle("Use HTTPS", isOn: $useHTTPS)
            }
            Toggle("Anonymous login", isOn: $isAnonymous)
            if !isAnonymous {
                TextField("Username", text: $username).textFieldStyle(.roundedBorder)
                SecureField("Password (saved in Keychain)", text: $password).textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    let conn = NetworkConnectionRecord(
                        name: name.isEmpty ? host : name,
                        protocolType: proto,
                        host: host.trimmingCharacters(in: .whitespaces),
                        port: Int(port) ?? 445,
                        username: username,
                        path: path.isEmpty ? "/" : path,
                        useHTTPS: useHTTPS,
                        isAnonymous: isAnonymous
                    )
                    appState.saveNetworkConnection(conn, password: password)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
                .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .frame(width: 440)
    }
}
