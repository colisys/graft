import XCTest
@testable import GraftCore

final class DesktopEntryParserTests: XCTestCase {
    func testParsesBasicEntry() throws {
        let contents = """
        [Desktop Entry]
        Type=Application
        Name=Example
        GenericName=Example App
        Comment=Hello world
        Exec=/usr/bin/example --flag %U
        Icon=example
        Categories=Utility;Development;
        Terminal=false
        """
        let entry = try XCTUnwrap(
            DesktopEntryParser.parse(contents: contents, filePath: "/usr/share/applications/example.desktop")
        )
        XCTAssertEqual(entry.name, "Example")
        XCTAssertEqual(entry.genericName, "Example App")
        XCTAssertEqual(entry.comment, "Hello world")
        XCTAssertEqual(entry.iconName, "example")
        XCTAssertEqual(entry.categories, ["Utility", "Development"])
        XCTAssertFalse(entry.terminal)
        XCTAssertFalse(entry.hidden)
        XCTAssertFalse(entry.noDisplay)
        XCTAssertEqual(entry.executableToken, "example")
    }

    func testPrefersChineseLocalizedName() throws {
        let contents = """
        [Desktop Entry]
        Type=Application
        Name=Example
        Name[zh_CN]=示例应用
        Comment=Hello
        Comment[zh_CN]=你好
        Exec=example
        """
        let entry = try XCTUnwrap(
            DesktopEntryParser.parse(contents: contents, filePath: "/tmp/example.desktop")
        )
        XCTAssertEqual(entry.name, "示例应用")
        XCTAssertEqual(entry.comment, "你好")
    }

    func testRejectsHiddenOnlyEntryWithoutExec() {
        let contents = """
        [Desktop Entry]
        Type=Application
        Name=No Exec
        """
        XCTAssertNil(DesktopEntryParser.parse(contents: contents, filePath: "/tmp/x.desktop"))
    }

    func testBatchParsing() {
        let output = """
        #GRAFT-FILE:/usr/share/applications/z.desktop
        [Desktop Entry]
        Type=Application
        Name=Zed
        Exec=zed %F

        #GRAFT-FILE:/usr/share/applications/a.desktop
        [Desktop Entry]
        Type=Application
        Name=Alpha
        Exec=alpha

        """
        let entries = DesktopEntryParser.parseBatch(output)
        XCTAssertEqual(entries.map(\.name), ["Alpha", "Zed"])
        XCTAssertEqual(entries.first?.filePath, "/usr/share/applications/a.desktop")
    }

    func testUnescapesValues() throws {
        let contents = """
        [Desktop Entry]
        Type=Application
        Name=Line\\sOne
        Exec=example
        """
        let entry = try XCTUnwrap(
            DesktopEntryParser.parse(contents: contents, filePath: "/tmp/x.desktop")
        )
        XCTAssertEqual(entry.name, "Line One")
    }
}

final class DesktopExecParserTests: XCTestCase {
    func testStripsFieldCodes() {
        XCTAssertEqual(
            DesktopExecParser.tokenize("/usr/bin/code --unity-launch %F"),
            ["/usr/bin/code", "--unity-launch"]
        )
        XCTAssertEqual(
            DesktopExecParser.tokenize("firefox %u"),
            ["firefox"]
        )
    }

    func testHandlesQuotes() {
        XCTAssertEqual(
            DesktopExecParser.tokenize("\"/opt/My App/app\" --flag \"%U\""),
            ["/opt/My App/app", "--flag"]
        )
        XCTAssertEqual(
            DesktopExecParser.tokenize("sh -c \"echo %% hi\""),
            ["sh", "-c", "echo % hi"]
        )
    }

    func testExecutableTokenSkipsEnv() {
        let entry = DesktopEntry(
            filePath: "/tmp/x.desktop",
            name: "X",
            exec: "env FOO=bar /usr/bin/x-app %f"
        )
        XCTAssertEqual(entry.executableToken, "x-app")
    }

    func testExpandsContextualFieldCodes() {
        XCTAssertEqual(
            DesktopExecParser.tokenize("app %c %k", name: "My App", filePath: "/tmp/x.desktop"),
            ["app", "My App", "/tmp/x.desktop"]
        )
        XCTAssertEqual(
            DesktopExecParser.tokenize("app %i", iconName: "myicon"),
            ["app", "--icon", "myicon"]
        )
        XCTAssertEqual(DesktopExecParser.tokenize("app %i"), ["app"])
    }
}

final class ShellQuoteTests: XCTestCase {
    func testLeavesSafeWordsUntouched() {
        XCTAssertEqual(ShellQuote.quote("code"), "code")
        XCTAssertEqual(ShellQuote.quote("/usr/bin/code"), "/usr/bin/code")
    }

    func testQuotesSpacesAndSingleQuotes() {
        XCTAssertEqual(ShellQuote.quote("a b"), "'a b'")
        XCTAssertEqual(ShellQuote.quote("a'b"), "'a'\\''b'")
        XCTAssertEqual(ShellQuote.quote(""), "''")
    }

    func testJoin() {
        XCTAssertEqual(ShellQuote.join(["/bin/ls", "a b"]), "/bin/ls 'a b'")
    }
}

final class HostArchitectureTests: XCTestCase {
    func testSclereidSupportIsX86Only() {
        XCTAssertTrue(HostArchitecture.x86_64.supportsSclereid)
        XCTAssertFalse(HostArchitecture.arm64.supportsSclereid)
    }

    func testSclereidResourcesClamp() {
        let low = SclereidResources(cpuCount: 0, memoryGB: 0)
        XCTAssertEqual(low.cpuCount, 1)
        XCTAssertEqual(low.memoryGB, 1)
        let high = SclereidResources(cpuCount: 99, memoryGB: 99)
        XCTAssertEqual(high.cpuCount, 8)
        XCTAssertEqual(high.memoryGB, 32)
    }
}

final class SclereidConfigurationTests: XCTestCase {
    func testSessionConfigurationRoundTrip() throws {
        let entry = DesktopEntry(
            filePath: "/usr/share/applications/firefox.desktop",
            name: "Firefox",
            exec: "firefox %u",
            iconName: "firefox"
        )
        let configuration = SclereidSessionConfiguration.from(
            entry: entry,
            resources: SclereidResources(cpuCount: 3, memoryGB: 4),
            presetID: "firefox",
            sessionID: "test-session"
        )
        let data = try configuration.encodedJSON()
        let decoded = try JSONDecoder().decode(SclereidSessionConfiguration.self, from: data)
        XCTAssertEqual(decoded.appName, "Firefox")
        XCTAssertEqual(decoded.launchTokens, ["firefox"])
        XCTAssertEqual(decoded.presetID, "firefox")
        XCTAssertEqual(decoded.resources.cpuCount, 3)
        XCTAssertEqual(decoded.sessionID, "test-session")
    }

    func testDAXLayoutFitsRegion() {
        XCTAssertLessThanOrEqual(
            SclereidConstants.daxSlots * SclereidConstants.daxSlotRange,
            SclereidConstants.daxRegionBytes
        )
    }

    func testAPKRepositoriesUseSignedHTTPMirror() {
        XCTAssertTrue(SclereidConstants.apkRepositories.allSatisfy { $0.hasPrefix("http://") })
    }
}

final class LauncherScriptBuilderTests: XCTestCase {
    private func makeConfiguration() -> LauncherConfiguration {
        var tools = ToolLocations()
        tools.qemu = "/opt/homebrew/bin/qemu-system-x86_64"
        return LauncherConfiguration(
            tools: tools,
            resources: SclereidResources(cpuCount: 2, memoryGB: 2),
            presetID: "firefox",
            qemuPath: tools.qemu
        )
    }

    func testScriptUsesSclereidNativeLauncherOnly() {
        let entry = DesktopEntry(
            filePath: "/usr/share/applications/firefox.desktop",
            name: "Firefox",
            exec: "firefox %u"
        )
        let script = LauncherScriptBuilder.build(
            entry: entry,
            configuration: makeConfiguration(),
            sessionID: "firefox"
        )
        XCTAssertTrue(script.hasPrefix("#!/bin/bash"))
        XCTAssertTrue(script.contains("session.json"))
        XCTAssertTrue(script.contains("MacOS/launcher"))
        XCTAssertFalse(script.contains("colima"))
        XCTAssertFalse(script.contains("docker"))
        XCTAssertFalse(script.contains("xquartz"))
        XCTAssertFalse(script.contains("xrandr"))
        XCTAssertFalse(script.contains("XQuartz"))
    }

    func testGeneratedScriptHasValidBashSyntax() throws {
        let entry = DesktopEntry(
            filePath: "/usr/share/applications/firefox.desktop",
            name: "Firefox",
            exec: "firefox %u"
        )
        let script = LauncherScriptBuilder.build(
            entry: entry,
            configuration: makeConfiguration(),
            sessionID: "firefox"
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-script-\(UUID().uuidString).sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n", url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testEmbeddedNewlineInDesktopPathCannotInjectShell() {
        let entry = DesktopEntry(
            filePath: "/tmp/evil.desktop\ntouch /tmp/pwned",
            name: "Evil",
            exec: "evil"
        )
        let script = LauncherScriptBuilder.build(
            entry: entry,
            configuration: makeConfiguration(),
            sessionID: "evil"
        )
        XCTAssertFalse(script.contains("\ntouch /tmp/pwned"))
    }
}

@MainActor
final class AppWrapperGeneratorTests: XCTestCase {
    private func withTemporaryWrappers(_ body: (AppWrapperGenerator, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-wrapper-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let helper = directory.appendingPathComponent("GraftLauncher")
        try Data([0xcf, 0xfa, 0xed, 0xfe, 0x00, 0x00, 0x00, 0x00]).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let previous = ProcessInfo.processInfo.environment["GRAFT_WRAPPERS_DIR"]
        setenv("GRAFT_WRAPPERS_DIR", directory.appendingPathComponent("Apps").path, 1)
        defer {
            if let previous { setenv("GRAFT_WRAPPERS_DIR", previous, 1) }
            else { unsetenv("GRAFT_WRAPPERS_DIR") }
        }

        var tools = ToolLocations()
        tools.iconutil = nil
        let log = LogStore()
        let generator = AppWrapperGenerator(log: log, launcherHelperOverride: helper)
        try await body(generator, directory)
    }

    func testGenerateWritesSclereidBundle() async throws {
        try await withTemporaryWrappers { generator, _ in
            let entry = DesktopEntry(
                filePath: "/usr/share/applications/firefox.desktop",
                name: "Firefox",
                exec: "firefox %u",
                iconName: "firefox"
            )
            let configuration = LauncherConfiguration(
                tools: ToolLocations(),
                resources: SclereidResources(cpuCount: 2, memoryGB: 2),
                presetID: "firefox"
            )
            let app = try await generator.generate(entry: entry, icon: nil, configuration: configuration)
            let contents = app.bundleURL.appendingPathComponent("Contents", isDirectory: true)
            let plistData = try Data(contentsOf: contents.appendingPathComponent("Info.plist"))
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
            XCTAssertEqual(plist["GraftRuntime"] as? String, "Sclereid")
            XCTAssertEqual(plist["GraftPresetID"] as? String, "firefox")
            XCTAssertEqual(plist["GraftGeneratedBy"] as? String, "Graft")
            XCTAssertEqual(AppWrapperGenerator.scanWrappedApps(), [app])

            let sessionData = try Data(contentsOf: contents.appendingPathComponent("Resources/session.json"))
            let session = try JSONDecoder().decode(SclereidSessionConfiguration.self, from: sessionData)
            XCTAssertEqual(session.appName, "Firefox")
            XCTAssertEqual(session.launchTokens, ["firefox"])

            let script = try String(contentsOf: contents.appendingPathComponent("Resources/launch.sh"), encoding: .utf8)
            XCTAssertTrue(script.contains("session.json"))
            XCTAssertFalse(script.contains("colima"))
            XCTAssertFalse(script.contains("docker"))
            XCTAssertFalse(script.contains("xquartz"))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: contents.appendingPathComponent("MacOS/launcher").path))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: contents.appendingPathComponent("Resources/Sclereid/bridge").path))
        }
    }

    func testUpgradeRequiresCurrentSessionAndNativeLauncher() async throws {
        try await withTemporaryWrappers { generator, _ in
            let entry = DesktopEntry(filePath: "/demo.desktop", name: "Demo", exec: "demo", iconName: nil)
            var config = LauncherConfiguration(tools: ToolLocations(), resources: .init(cpuCount: 2, memoryGB: 2))
            let app = try await generator.generate(entry: entry, icon: nil, configuration: config)
            let contents = app.bundleURL.appendingPathComponent("Contents")
            let session = contents.appendingPathComponent("Resources/session.json")
            let script = contents.appendingPathComponent("Resources/launch.sh")
            let launcher = contents.appendingPathComponent("MacOS/launcher")
            config.outputScale = 2
            XCTAssertTrue(generator.upgradeLauncherScript(at: app.bundleURL, entry: entry, configuration: config))
            XCTAssertEqual(try SclereidSessionConfiguration.load(from: session).outputScale, 2)
            XCTAssertFalse(generator.upgradeLauncherScript(at: app.bundleURL, entry: entry, configuration: config))

            config.outputScale = 1
            let valid = try Data(contentsOf: session)
            let originalScript = try Data(contentsOf: script)
            try FileManager.default.removeItem(at: session)
            XCTAssertTrue(AppWrapperGenerator.scanWrappedApps().isEmpty)
            XCTAssertFalse(generator.upgradeLauncherScript(at: app.bundleURL, entry: entry, configuration: config))
            XCTAssertFalse(FileManager.default.fileExists(atPath: session.path))

            let invalid = Data("{}".utf8)
            try invalid.write(to: session)
            XCTAssertTrue(AppWrapperGenerator.scanWrappedApps().isEmpty)
            XCTAssertFalse(generator.upgradeLauncherScript(at: app.bundleURL, entry: entry, configuration: config))
            XCTAssertEqual(try Data(contentsOf: session), invalid)

            try valid.write(to: session)
            let shell = Data("#!/bin/sh\nexit 0\n".utf8)
            try shell.write(to: launcher)
            XCTAssertTrue(AppWrapperGenerator.scanWrappedApps().isEmpty)
            XCTAssertFalse(generator.upgradeLauncherScript(at: app.bundleURL, entry: entry, configuration: config))
            XCTAssertEqual(try Data(contentsOf: session), valid)
            XCTAssertEqual(try Data(contentsOf: launcher), shell)
            XCTAssertEqual(try Data(contentsOf: script), originalScript)
        }
    }

    func testGenerationRefusesUnrelatedBundles() async throws {
        try await withTemporaryWrappers { generator, _ in
            let entry = DesktopEntry(filePath: "/demo.desktop", name: "Demo", exec: "demo", iconName: nil)
            let other = DesktopEntry(filePath: "/other.desktop", name: "Demo", exec: "other", iconName: nil)
            let config = LauncherConfiguration(tools: ToolLocations(), resources: .init(cpuCount: 2, memoryGB: 2))
            let app = try await generator.generate(entry: entry, icon: nil, configuration: config)
            let plistURL = app.bundleURL.appendingPathComponent("Contents/Info.plist")
            let original = try Data(contentsOf: plistURL)
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any])
            for key: String? in [nil, "GraftRuntime", "GraftGeneratedBy"] {
                var candidate = plist
                if let key { candidate.removeValue(forKey: key) }
                let data = try PropertyListSerialization.data(fromPropertyList: candidate, format: .xml, options: 0)
                try data.write(to: plistURL)
                let requested = key == nil ? other : entry
                if key != nil { XCTAssertTrue(AppWrapperGenerator.scanWrappedApps().isEmpty) }
                var changed = config
                changed.outputScale = 2
                XCTAssertFalse(generator.upgradeLauncherScript(at: app.bundleURL, entry: requested, configuration: changed))
                do {
                    try await generator.generate(entry: requested, icon: nil, configuration: config)
                    XCTFail("Overwrote a different application")
                } catch GraftError.wrapperGenerationFailed(let message) {
                    XCTAssertTrue(message.contains(app.bundleURL.path))
                }
                XCTAssertEqual(try Data(contentsOf: plistURL), data)
            }
        }
    }
}

final class InstallationRegistryTests: XCTestCase {
    func testMixedRegistryPreservesOriginalAndLoadsOnlyCurrentRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("installations.json")
        let original = Data("""
        [{"name":"Old","installedAt":0},
         {"name":"Other","guestID":"Other","installedAt":0},
         {"name":"Demo","guestID":"Sclereid","installedAt":0}]
        """.utf8)
        try original.write(to: url)
        let registry = InstallationRegistry(fileURL: url)
        XCTAssertEqual(registry.all().map(\.name), ["Demo"])
        XCTAssertEqual(try Data(contentsOf: url), original)
        registry.upsert(InstalledApplication(presetID: "new", name: "New"))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.pathExtension == "bak" })
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(InstallationRegistry(fileURL: url).all().map(\.name), ["Demo", "New"])
    }
}

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

final class ProcessRunnerTests: XCTestCase {
    func testCapturesStdoutAndExitCode() async throws {
        let result = try await ProcessRunner().run("/bin/echo", ["hello"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertTrue(result.succeeded)
    }

    func testStreamsCarriageReturnProgress() async throws {
        let collector = LineCollector()
        _ = try await ProcessRunner().run(
            "/bin/sh",
            ["-c", "printf 'one\\rtwo\\r\\nthree\\n'"],
            onLine: { collector.append($0) }
        )
        let lines = collector.snapshot
        XCTAssertTrue(lines.contains("one"))
        XCTAssertTrue(lines.contains("two"))
        XCTAssertTrue(lines.contains("three"))
    }

    func testReportsNonZeroExit() async throws {
        let result = try await ProcessRunner().run("/bin/sh", ["-c", "echo oops >&2; exit 7"])
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.stderr.contains("oops"))
    }

    func testTimeoutTerminatesProcess() async {
        do {
            _ = try await ProcessRunner().run(
                "/bin/sleep",
                ["5"],
                options: RunOptions(timeout: 0.3)
            )
            XCTFail("Expected timeout")
        } catch let error as ProcessRunnerError {
            guard case .timedOut = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}

final class PresetCatalogTests: XCTestCase {
    func testPresetsHaveUniqueIdentifiers() {
        let identifiers = PresetCatalog.all.map(\.id)
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
        XCTAssertFalse(PresetCatalog.all.isEmpty)
        XCTAssertTrue(PresetCatalog.all.allSatisfy { !$0.packages.isEmpty })
    }
}
