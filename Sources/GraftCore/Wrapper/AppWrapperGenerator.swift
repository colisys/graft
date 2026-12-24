import Foundation
import AppKit

/// A macOS `.app` generated from a Linux desktop entry running in Sclereid.
public struct WrappedApp: Identifiable, Hashable, Sendable {
    public let name: String
    public let bundleURL: URL
    public let desktopFile: String?
    public let presetID: String?
    public let exec: String?

    public var id: String { bundleURL.path }

    public init(
        name: String,
        bundleURL: URL,
        desktopFile: String?,
        presetID: String? = nil,
        exec: String? = nil
    ) {
        self.name = name
        self.bundleURL = bundleURL.resolvingSymlinksInPath()
        self.desktopFile = desktopFile
        self.presetID = presetID
        self.exec = exec
    }
}

/// Builds native `.app` bundles under `~/Applications/AquaLinux Apps/`.
///
/// Each bundle contains Info.plist, an optional `.icns`, a `session.json`
/// describing the Sclereid application, a clean `launch.sh` entry point, and
/// the native `GraftLauncher` executable that reads `session.json` and hosts
/// the guest session directly through GraftCore.
@MainActor
public final class AppWrapperGenerator {
    public nonisolated let log: LogStore
    private let runner: ProcessRunner
    private let iconComposer: IconComposer
    private let fileManager = FileManager.default
    private let launcherHelperOverride: URL?

    public init(
        log: LogStore,
        runner: ProcessRunner = .shared,
        launcherHelperOverride: URL? = nil
    ) {
        self.log = log
        self.runner = runner
        self.iconComposer = IconComposer(runner: runner)
        self.launcherHelperOverride = launcherHelperOverride
    }

    public static var wrappersDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["GRAFT_WRAPPERS_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent(GraftConstants.appFolderName, isDirectory: true)
    }

    public static func scanWrappedApps() -> [WrappedApp] {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: wrappersDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { currentWrapper(at: $0)?.app }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func currentWrapper(at url: URL, matching entry: DesktopEntry? = nil)
        -> (app: WrappedApp, session: SclereidSessionConfiguration)? {
        let manager = FileManager.default
        func type(_ path: URL) -> FileAttributeType? {
            let attributes = try? manager.attributesOfItem(atPath: path.path)
            return attributes?[.type] as? FileAttributeType
        }
        let contents = url.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let macOS = contents.appendingPathComponent("MacOS")
        let plistURL = contents.appendingPathComponent("Info.plist")
        let sessionURL = resources.appendingPathComponent("session.json")
        let launcher = macOS.appendingPathComponent("launcher")
        let scriptType = type(resources.appendingPathComponent("launch.sh"))
        guard url.pathExtension == "app",
              [url, contents, resources, macOS].allSatisfy({ type($0) == .typeDirectory }),
              scriptType == nil || scriptType == .typeRegular,
              [plistURL, sessionURL, launcher].allSatisfy({ type($0) == .typeRegular }),
              let data = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["GraftGeneratedBy"] as? String == "Graft",
              plist["GraftRuntime"] as? String == GraftConstants.runtimeName,
              plist["CFBundleExecutable"] as? String == "launcher",
              let session = try? SclereidSessionConfiguration.load(from: sessionURL),
              !session.sessionID.isEmpty, !session.launchTokens.isEmpty,
              plist["CFBundleIdentifier"] as? String == GraftConstants.appBundleIdentifierPrefix + session.sessionID,
              let desktopFile = plist["GraftDesktopFile"] as? String, desktopFile == session.desktopFile,
              manager.isExecutableFile(atPath: launcher.path),
              let handle = try? FileHandle(forReadingFrom: launcher) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4),
              [Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xca, 0xfe, 0xba, 0xbe]),
               Data([0xca, 0xfe, 0xba, 0xbf])].contains(magic) else { return nil }
        if let entry {
            guard desktopFile == entry.filePath, !desktopFile.isEmpty || session.exec == entry.exec else { return nil }
        }
        let app = WrappedApp(
            name: plist["CFBundleDisplayName"] as? String ?? session.appName,
            bundleURL: url,
            desktopFile: desktopFile,
            presetID: plist["GraftPresetID"] as? String,
            exec: session.exec
        )
        return (app, session)
    }

    @discardableResult
    public func generate(
        entry: DesktopEntry,
        icon: IconAsset?,
        configuration: LauncherConfiguration
    ) async throws -> WrappedApp {
        try fileManager.createDirectory(
            at: Self.wrappersDirectory,
            withIntermediateDirectories: true
        )

        let appName = sanitizeBundleName(entry.name, fallback: entry.executableToken)
        let bundleName = "\(appName) [Sclereid]"
        let bundleURL = Self.wrappersDirectory
            .appendingPathComponent(bundleName, isDirectory: true)
            .appendingPathExtension("app")
        let stagingURL = Self.wrappersDirectory
            .appendingPathComponent(".\(UUID().uuidString).app", isDirectory: true)
        defer { try? fileManager.removeItem(at: stagingURL) }

        let contentsURL = stagingURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        var hasIcon = false
        if let icnsURL = try? await iconComposer.makeICNS(
            asset: icon,
            appName: entry.name,
            tools: configuration.tools
        ) {
            let destination = resourcesURL.appendingPathComponent("AppIcon.icns")
            try? fileManager.removeItem(at: destination)
            do {
                try fileManager.copyItem(at: icnsURL, to: destination)
                hasIcon = true
            } catch {
                log.append("复制图标失败：\(error.localizedDescription)", level: .warning)
            }
            try? fileManager.removeItem(at: icnsURL.deletingLastPathComponent())
        }

        let slug = sanitizeIdentifier(bundleName)
        let sessionID = slug
        let bundleIdentifier = GraftConstants.appBundleIdentifierPrefix + slug

        var plist: [String: Any] = [
            "CFBundleName": entry.name,
            "CFBundleDisplayName": entry.name,
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleVersion": "1.0",
            "CFBundleShortVersionString": "1.0",
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "launcher",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleDevelopmentRegion": "zh_CN",
            "LSMinimumSystemVersion": "13.0",
            "LSApplicationCategoryType": "public.app-category.utilities",
            "NSHighResolutionCapable": true,
            "NSSupportsAutomaticGraphicsSwitching": true,
            "LSUIElement": false,
            "GraftGeneratedBy": "Graft",
            "GraftRuntime": GraftConstants.runtimeName,
            "GraftDesktopFile": entry.filePath,
            "GraftExec": entry.exec
        ]
        if let presetID = configuration.presetID, !presetID.isEmpty {
            plist["GraftPresetID"] = presetID
        }
        if hasIcon {
            plist["CFBundleIconFile"] = "AppIcon"
        }

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let session = configuration.sessionConfiguration(entry: entry, sessionID: sessionID)
        try session.encodedJSON().write(
            to: resourcesURL.appendingPathComponent("session.json"),
            options: .atomic
        )

        let script = LauncherScriptBuilder.build(
            entry: entry,
            configuration: configuration,
            sessionID: sessionID
        )
        let scriptURL = resourcesURL.appendingPathComponent("launch.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        guard let helper = launcherHelperURL() else {
            throw GraftError.wrapperGenerationFailed("未找到 GraftLauncher；请先从项目构建 GraftLauncher。")
        }
        let launcherURL = macOSURL.appendingPathComponent("launcher")
        try fileManager.copyItem(at: helper, to: launcherURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

        try copyBridgeResource(into: resourcesURL)

        if fileManager.fileExists(atPath: bundleURL.path) {
            guard let existing = Self.currentWrapper(at: bundleURL, matching: entry)?.app,
                  existing.presetID == nil || existing.presetID == configuration.presetID else {
                throw GraftError.wrapperGenerationFailed("已存在同名应用，未覆盖：\(bundleURL.path)")
            }
            _ = try fileManager.replaceItemAt(bundleURL, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: bundleURL)
        }

        if let lsregister = configuration.tools.lsregister {
            _ = try? await runner.run(
                lsregister,
                ["-f", bundleURL.path],
                options: RunOptions(timeout: 20)
            )
        }

        log.append("已生成 \(bundleName).app（\(entry.name)）", level: .success)
        return WrappedApp(
            name: entry.name,
            bundleURL: bundleURL,
            desktopFile: entry.filePath,
            presetID: configuration.presetID,
            exec: entry.exec
        )
    }

    @discardableResult
    public func upgradeLauncherScript(
        at bundleURL: URL,
        entry: DesktopEntry,
        configuration: LauncherConfiguration
    ) -> Bool {
        let resourcesURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        let scriptURL = resourcesURL.appendingPathComponent("launch.sh")
        let sessionURL = resourcesURL.appendingPathComponent("session.json")
        let bundleName = bundleURL.deletingPathExtension().lastPathComponent
        guard let existing = Self.currentWrapper(at: bundleURL, matching: entry) else { return false }
        let sessionID = existing.session.sessionID
        guard !SessionRegistry.activeSessions().contains(where: { $0.id.hasPrefix(sessionID + ".") }) else {
            log.append("\(bundleName).app 正在运行，下次启动 Graft 时再更新启动器", level: .info)
            return false
        }

        var configuration = configuration
        configuration.presetID = existing.app.presetID
        let session = configuration.sessionConfiguration(entry: entry, sessionID: sessionID)
        let script = LauncherScriptBuilder.build(entry: entry, configuration: configuration, sessionID: sessionID)
        let currentScript = try? String(contentsOf: scriptURL, encoding: .utf8)
        guard script != currentScript || session != existing.session else { return false }
        do {
            try session.encodedJSON().write(to: sessionURL, options: .atomic)
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            log.append("已更新 \(bundleName).app 的 Sclereid 启动器", level: .info)
            return true
        } catch {
            log.append("更新 \(bundleName).app 启动器失败：\(error.localizedDescription)", level: .warning)
            return false
        }
    }

    // MARK: - Helpers

    private func copyBridgeResource(into resourcesURL: URL) throws {
        guard let bridge = SclereidPaths.bundledBridgeURL else {
            log.append("未找到 Sclereid 来宾桥资源；生成的 .app 依赖已准备的运行环境。", level: .warning)
            return
        }
        let directory = resourcesURL.appendingPathComponent("Sclereid", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("bridge")
        try? fileManager.removeItem(at: destination)
        try fileManager.copyItem(at: bridge, to: destination)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
    }

    private func launcherHelperURL() -> URL? {
        if let launcherHelperOverride,
           fileManager.isExecutableFile(atPath: launcherHelperOverride.path) {
            return launcherHelperOverride
        }
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("GraftLauncher"))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("GraftLauncher"))
        if let executable = Bundle.main.executableURL {
            candidates.append(
                executable.deletingLastPathComponent().appendingPathComponent("GraftLauncher")
            )
        }
        if let argv0 = CommandLine.arguments.first {
            candidates.append(
                URL(fileURLWithPath: argv0)
                    .deletingLastPathComponent()
                    .appendingPathComponent("GraftLauncher")
            )
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    private func sanitizeBundleName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = base
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "Linux App" : String(cleaned.prefix(80))
    }

    private func sanitizeIdentifier(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        var result = name
            .lowercased()
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        if result.first.map({ !($0.isLetter) }) ?? true {
            result.insert("a", at: 0)
        }
        let slug = String(result)
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "linux-app" : slug
    }
}
