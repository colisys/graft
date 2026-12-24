import Foundation

/// A persisted record of an application installed into the Sclereid guest.
public struct InstalledApplication: Codable, Identifiable, Hashable, Sendable {
    public var presetID: String?
    public var name: String
    public var guestID: String
    public var bundlePath: String?
    public var desktopFile: String?
    public var installedAt: Date

    public var id: String {
        "\(guestID)|\(presetID ?? bundlePath ?? name)"
    }

    public init(
        presetID: String?,
        name: String,
        guestID: String = GraftConstants.runtimeName,
        bundlePath: String? = nil,
        desktopFile: String? = nil,
        installedAt: Date = Date()
    ) {
        self.presetID = presetID
        self.name = name
        self.guestID = guestID
        self.bundlePath = bundlePath
        self.desktopFile = desktopFile
        self.installedAt = installedAt
    }
}

/// JSON-backed registry written to
/// `~/Library/Application Support/Graft/installations.json`.
public final class InstallationRegistry: @unchecked Sendable {
    public static let shared = InstallationRegistry()

    private let lock = NSLock()
    private var records: [InstalledApplication] = []
    private let fileURL: URL
    private var originalData: Data?
    private var needsBackup = false

    private struct Row: Decodable {
        let record: InstalledApplication?

        init(from decoder: Decoder) throws {
            let value = try? InstalledApplication(from: decoder)
            record = value?.guestID == GraftConstants.runtimeName ? value : nil
        }
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? SessionRegistry.supportDirectory
            .appendingPathComponent("installations.json")
        load()
    }

    public func all() -> [InstalledApplication] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func upsert(_ record: InstalledApplication) {
        lock.lock()
        defer { lock.unlock() }
        guard record.guestID == GraftConstants.runtimeName else { return }
        if let index = records.firstIndex(where: {
            $0.id == record.id || ($0.presetID == nil && record.bundlePath != nil && $0.bundlePath == record.bundlePath)
        }) {
            records[index] = record
        } else {
            records.append(record)
        }
        saveLocked()
    }

    public func remove(id: String) {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll { $0.id == id }
        saveLocked()
    }

    public func remove(presetID: String) {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll { $0.presetID == presetID }
        saveLocked()
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll()
        saveLocked()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        originalData = data
        guard let rows = try? JSONDecoder().decode([Row].self, from: data) else {
            needsBackup = true
            return
        }
        records = rows.compactMap(\.record)
        needsBackup = rows.count != records.count
    }

    private func saveLocked() {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(records) else { return }
        if let originalData {
            guard (try? Data(contentsOf: fileURL)) == originalData else { return }
            if needsBackup {
                let backup = fileURL.appendingPathExtension("\(UUID().uuidString).bak")
                guard (try? originalData.write(to: backup, options: .withoutOverwriting)) != nil else { return }
                needsBackup = false
            }
            guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        } else {
            guard (try? data.write(to: fileURL, options: .withoutOverwriting)) != nil else { return }
        }
        originalData = data
    }
}
