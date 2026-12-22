import Foundation

/// Host CPU / memory allocation for the Sclereid guest VM.
public struct SclereidResources: Codable, Equatable, Sendable {
    public var cpuCount: Int
    public var memoryGB: Int

    public init(cpuCount: Int, memoryGB: Int) {
        self.cpuCount = max(1, min(8, cpuCount))
        self.memoryGB = max(1, min(32, memoryGB))
    }

    public var memoryMegabytes: Int { memoryGB * 1024 }
    public var maxMemoryMegabytes: Int { memoryMegabytes + 1024 }
}

/// Fixed guest build and frame transport constants shared with the accepted M2 kernel.
public enum SclereidConstants {
    public static let alpineVersion = "3.22.2"
    public static let alpineBranch = "v3.22"
    public static let alpineMirrorBases = [
        "http://mirrors.aliyun.com/alpine",
        "http://mirrors.tuna.tsinghua.edu.cn/alpine",
        "http://dl-cdn.alpinelinux.org/alpine"
    ]
    public static let isoFileName = "alpine-standard-\(alpineVersion)-x86_64.iso"
    public static var isoDownloadURLs: [URL] {
        alpineMirrorBases.compactMap {
            URL(string: "\($0)/\(alpineBranch)/releases/x86_64/\(isoFileName)")
        }
    }
    public static var isoDownloadURL: URL { isoDownloadURLs[0] }
    public static let isoSHA256 = "f6a265f0696d328c8f87814a0d6bfa362d1434e500cb80a48796b1c9d204cee0"
    public static let minirootfsFileName = "alpine-minirootfs-\(alpineVersion)-x86_64.tar.gz"
    public static var minirootfsDownloadURLs: [URL] {
        alpineMirrorBases.compactMap {
            URL(string: "\($0)/\(alpineBranch)/releases/x86_64/\(minirootfsFileName)")
        }
    }
    public static var minirootfsDownloadURL: URL { minirootfsDownloadURLs[0] }
    public static let minirootfsSHA256 = "412454ed98025ad9cd910d13f3d448b184e81502baa83180e89f98d0f13674be"
    public static let kernelFileName = "vmlinuz-lts"
    public static let initramfsFileName = "initramfs-lts"
    public static let guestHostname = "localhost"

    /// Alpine's apk client aborts TLS under QEMU's user-network stack here; the
    /// package index and APKs are signed and verified by apk.
    public static func apkRepositories(mirrorBase: String) -> [String] {
        [
            "\(mirrorBase)/\(alpineBranch)/main",
            "\(mirrorBase)/\(alpineBranch)/community"
        ]
    }
    public static var apkRepositories: [String] {
        apkRepositories(mirrorBase: alpineMirrorBases[0])
    }
    public static let guestRuntimePackages = [
        "wayland-libs-client",
        "wayland-libs-server",
        "libxkbcommon",
        "libffi",
        "xkeyboard-config",
        "sudo"
    ]
    public static let guestBuildPackages = ["build-base"]

    public static let daxSlots = 8
    public static let daxPrefix = 32
    public static let maxSurfaceWidth = 896
    public static let maxSurfaceHeight = 720
    public static let daxSlotRange = (daxPrefix + maxSurfaceWidth * maxSurfaceHeight * 4 + 4095) & ~4095
    public static let daxRegionBytes = 32 << 20
    public static let protocolVersion: UInt32 = 2
    public static let protocolProfile: UInt32 = 2
    public static let maxMessageBytes = 1024

    public static let guestMountRoot = "/graft"
    public static let guestBridgePath = "/opt/graft/bridge"
    public static let guestRuntimeDirectory = "/tmp/m2"
    public static let guestWaylandDisplay = "m2"
    public static let guestLogDirectory = "/var/log"
    public static let guestHome = "/home/graft"
}

/// Paths owned by Graft's Sclereid runtime in Application Support and /tmp.
public enum SclereidPaths {
    public static var supportDirectory: URL {
        SessionRegistry.supportDirectory.appendingPathComponent("Sclereid", isDirectory: true)
    }

    public static var imagesDirectory: URL {
        supportDirectory.appendingPathComponent("images", isDirectory: true)
    }

    public static var rootfsDirectory: URL {
        supportDirectory.appendingPathComponent("rootfs", isDirectory: true)
    }

    public static var isoURL: URL {
        imagesDirectory.appendingPathComponent(SclereidConstants.isoFileName)
    }

    public static var minirootfsURL: URL {
        imagesDirectory.appendingPathComponent(SclereidConstants.minirootfsFileName)
    }

    public static var kernelURL: URL {
        imagesDirectory.appendingPathComponent(SclereidConstants.kernelFileName)
    }

    public static var initramfsURL: URL {
        imagesDirectory.appendingPathComponent(SclereidConstants.initramfsFileName)
    }

    public static var runtimeLockURL: URL {
        supportDirectory.appendingPathComponent("runtime.lock")
    }

    public static var preparedMarkerURL: URL {
        supportDirectory.appendingPathComponent("runtime.ready")
    }

    public static var guestBridgeURL: URL {
        rootfsDirectory.appendingPathComponent(String(SclereidConstants.guestBridgePath.dropFirst()))
    }

    public static var bundledBridgeURL: URL? {
        if let override = ProcessInfo.processInfo.environment["GRAFT_SCLEREID_BRIDGE"],
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let url = Bundle.module.url(forResource: "bridge", withExtension: nil, subdirectory: "Sclereid"),
           FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        if let resource = Bundle.main.resourceURL {
            let url = resource.appendingPathComponent("Sclereid/bridge")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    public static func hostURL(forGuestPath guestPath: String) -> URL? {
        guard guestPath.hasPrefix("/"), !guestPath.contains("..") else { return nil }
        let relative = String(guestPath.dropFirst())
        return rootfsDirectory.appendingPathComponent(relative)
    }

    public static func guestPath(forHostURL url: URL) -> String? {
        let root = rootfsDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return "/" }
        guard path.hasPrefix(root + "/") else { return nil }
        return "/" + String(path.dropFirst(root.count + 1))
    }

    public static func prepareDirectories() throws {
        let manager = FileManager.default
        for directory in [supportDirectory, imagesDirectory, imagesDirectory.deletingLastPathComponent()] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Unix domain sockets must stay under macOS' 104-byte sun_path limit.
    public static func makeSessionDirectory() throws -> URL {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let directory = URL(fileURLWithPath: "/tmp/graft-\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }
}

/// Per-application configuration embedded in a generated `.app` or passed to
/// the Sclereid host helper.
public struct SclereidSessionConfiguration: Codable, Equatable, Sendable {
    public var appName: String
    public var desktopFile: String?
    public var exec: String
    public var launchTokens: [String]
    public var iconName: String?
    public var presetID: String?
    public var resources: SclereidResources
    public var qemuPath: String?
    public var outputScale: Int
    public var sessionID: String

    public init(
        appName: String,
        desktopFile: String? = nil,
        exec: String,
        launchTokens: [String]? = nil,
        iconName: String? = nil,
        presetID: String? = nil,
        resources: SclereidResources,
        qemuPath: String? = nil,
        outputScale: Int = 1,
        sessionID: String = UUID().uuidString
    ) {
        self.appName = appName
        self.desktopFile = desktopFile
        self.exec = exec
        self.launchTokens = launchTokens ?? (exec.isEmpty ? [] : ["/bin/sh", "-lc", exec])
        self.iconName = iconName
        self.presetID = presetID
        self.resources = resources
        self.qemuPath = qemuPath
        self.outputScale = max(1, min(2, outputScale))
        self.sessionID = sessionID
    }

    public static func from(
        entry: DesktopEntry,
        resources: SclereidResources,
        presetID: String? = nil,
        qemuPath: String? = nil,
        sessionID: String? = nil
    ) -> SclereidSessionConfiguration {
        let tokens = entry.execTokens.isEmpty ? ["/bin/sh", "-lc", entry.exec] : entry.execTokens
        return SclereidSessionConfiguration(
            appName: entry.name,
            desktopFile: entry.filePath,
            exec: entry.exec,
            launchTokens: tokens,
            iconName: entry.iconName,
            presetID: presetID,
            resources: resources,
            qemuPath: qemuPath,
            sessionID: sessionID ?? UUID().uuidString
        )
    }

    public func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func load(from url: URL) throws -> SclereidSessionConfiguration {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SclereidSessionConfiguration.self, from: data)
    }
}
