import Foundation
import Darwin

/// A GUI application session started by a Sclereid launcher or Graft.
public struct GraftSession: Identifiable, Sendable {
    public let id: String
    public let pid: Int32
    public let startedAt: Date
    public let appName: String
    public let runtimeIdentifier: String?
    public let sessionDirectory: String?

    public init(
        id: String,
        pid: Int32,
        startedAt: Date,
        appName: String,
        runtimeIdentifier: String? = nil,
        sessionDirectory: String? = nil
    ) {
        self.id = id
        self.pid = pid
        self.startedAt = startedAt
        self.appName = appName
        self.runtimeIdentifier = runtimeIdentifier
        self.sessionDirectory = sessionDirectory
    }
}

/// Tracks live Sclereid application sessions using marker files.
public enum SessionRegistry {
    public static var supportDirectory: URL {
        let base: URL
        if let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            base = url
        } else {
            base = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        return base.appendingPathComponent("Graft", isDirectory: true)
    }

    public static var sessionsDirectory: URL {
        supportDirectory.appendingPathComponent("sessions", isDirectory: true)
    }

    public static var logsDirectory: URL {
        supportDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    public static func prepare() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
    }

    /// Marker format: `pid<TAB>unix-timestamp<TAB>appName<TAB>runtime<TAB>sessionDirectory`.
    /// Older five-field markers from the container path are parsed so
    /// stale-session cleanup continues to work during migration.
    public static func activeSessions() -> [GraftSession] {
        scan().active
    }

    public static func takeStaleSessions() -> [GraftSession] {
        scan(removeStale: true).stale
    }

    public static func activeCount() -> Int {
        activeSessions().count
    }

    private static func scan(removeStale: Bool = false) -> (active: [GraftSession], stale: [GraftSession]) {
        prepare()
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: sessionsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        var active: [GraftSession] = []
        var stale: [GraftSession] = []

        for file in files where file.pathExtension == "session" {
            guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
                try? fileManager.removeItem(at: file)
                continue
            }
            let fields = contents
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\t", omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count >= 2,
                  let pid = Int32(fields[0]),
                  let timestamp = TimeInterval(fields[1]) else {
                try? fileManager.removeItem(at: file)
                continue
            }
            let session = GraftSession(
                id: file.lastPathComponent,
                pid: pid,
                startedAt: Date(timeIntervalSince1970: timestamp),
                appName: fields.count > 2 ? fields[2] : file.deletingPathExtension().lastPathComponent,
                runtimeIdentifier: fields.count > 3 && !fields[3].isEmpty ? fields[3] : nil,
                sessionDirectory: fields.count > 4 && !fields[4].isEmpty ? fields[4] : nil
            )
            if isProcessAlive(pid) {
                active.append(session)
            } else {
                stale.append(session)
                if removeStale {
                    try? fileManager.removeItem(at: file)
                }
            }
        }

        return (
            active.sorted { $0.startedAt < $1.startedAt },
            stale.sorted { $0.startedAt < $1.startedAt }
        )
    }

    @discardableResult
    public static func createMarker(
        id: String,
        pid: Int32 = getpid(),
        appName: String,
        runtimeIdentifier: String? = GraftConstants.runtimeName,
        sessionDirectory: String? = nil
    ) -> URL? {
        prepare()
        let safeID = id
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        let url = sessionsDirectory.appendingPathComponent("\(safeID).\(pid).session")
        let contents = "\(pid)\t\(Int(Date().timeIntervalSince1970))\t\(appName)\t\(runtimeIdentifier ?? "")\t\(sessionDirectory ?? "")\n"
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    public static func removeMarker(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
