import Foundation

public struct M3UEntry: Equatable {
    public let title: String
    public let location: String
    public let duration: Double?

    public init(title: String, location: String, duration: Double? = nil) {
        self.title = title
        self.location = location
        self.duration = duration
    }
}

public enum M3UParser {
    public static func parse(_ content: String) -> [M3UEntry] {
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var entries: [M3UEntry] = []
        var pendingTitle: String?
        var pendingDuration: Double?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTM3U") {
                continue
            } else if line.hasPrefix("#EXTINF:") {
                let payload = String(line.dropFirst("#EXTINF:".count))
                if let comma = payload.firstIndex(of: ",") {
                    let durPart = payload[..<comma].trimmingCharacters(in: .whitespaces)
                    pendingDuration = Double(durPart.components(separatedBy: " ").first ?? "")
                    pendingTitle = payload[payload.index(after: comma)...].trimmingCharacters(in: .whitespaces)
                } else {
                    pendingTitle = payload
                }
            } else if line.hasPrefix("#") {
                continue
            } else {
                let fallbackTitle = URL(fileURLWithPath: line).deletingPathExtension().lastPathComponent
                let resolvedTitle = (pendingTitle?.isEmpty == false ? pendingTitle! : fallbackTitle)
                entries.append(M3UEntry(title: resolvedTitle, location: line, duration: pendingDuration))
                pendingTitle = nil
                pendingDuration = nil
            }
        }
        return entries
    }

    public static func serialize(_ entries: [M3UEntry]) -> String {
        var lines = ["#EXTM3U"]
        for entry in entries {
            let dur = entry.duration.map { Int($0.rounded()) } ?? -1
            lines.append("#EXTINF:\(dur),\(entry.title)")
            lines.append(entry.location)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
