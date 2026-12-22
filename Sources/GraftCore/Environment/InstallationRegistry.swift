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

    private enum CodingKeys: String, CodingKey {
        case presetID, name, guestID, bundlePath, desktopFile, installedAt, containerName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.presetID = try container.decodeIfPresent(String.self, forKey: .presetID)
        self.name = try container.decode(String.self, forKey: .name)
        self.bundlePath = try container.decodeIfPresent(String.self, forKey: .bundlePath)
        self.desktopFile = try container.decodeIfPresent(String.self, forKey: .desktopFile)
        self.installedAt = try container.decodeIfPresent(Date.self, forKey: .installedAt) ?? Date()
        if let guestID = try container.decodeIfPresent(String.self, forKey: .guestID), !guestID.isEmpty {
            self.guestID = guestID
        } else if let legacy = try container.decodeIfPresent(String.self, forKey: .containerName), !legacy.isEmpty {
            self.guestID = legacy
        } else {
            self.guestID = GraftConstants.runtimeName
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(presetID, forKey: .presetID)
        try container.encode(name, forKey: .name)
        try container.encode(guestID, forKey: .guestID)
        try container.encodeIfPresent(bundlePath, forKey: .bundlePath)
        try container.encodeIfPresent(desktopFile, forKey: .desktopFile)
        try container.encode(installedAt, forKey: .installedAt)
    }
}

/// JSON-backed registry written to
/// `~/Library/Application Support/Graft/installations.json`.
public final class InstallationRegistry: @unchecked Sendable {
    public static let shared = InstallationRegistry()

    private let lock = NSLock()
    private var records: [InstalledApplication] = []
    private let fileURL: URL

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
        if let index = records.firstIndex(where: {
            $0.guestID == record.guestID
                && ($0.presetID == record.presetID
                    || ($0.presetID == nil && $0.bundlePath == record.bundlePath))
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
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else { return }
        do {
            records = try JSONDecoder().decode([InstalledApplication].self, from: data)
        } catch {
            let backup = fileURL.deletingPathExtension()
                .appendingPathExtension("corrupt.json")
            try? fileManager.removeItem(at: backup)
            try? fileManager.copyItem(at: fileURL, to: backup)
            records = []
        }
    }

    private func saveLocked() {
        let snapshot = records
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
