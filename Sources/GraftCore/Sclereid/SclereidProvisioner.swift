import Foundation
import CryptoKit

/// Downloads, extracts and maintains the Alpine guest image, the shared
/// rootfs and the accepted M2 guest bridge.
public enum SclereidProvisioner {
    public typealias Progress = @Sendable (String) -> Void

    public enum ProvisionError: Error, LocalizedError {
        case message(String)

        public var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }

    public static func resolveQEMU(preferred: String? = nil) -> String? {
        let fileManager = FileManager.default
        func usable(_ path: String?) -> String? {
            guard let path, !path.isEmpty, fileManager.isExecutableFile(atPath: path) else { return nil }
            return path
        }
        if let preferred = usable(preferred) { return preferred }
        if let env = usable(ProcessInfo.processInfo.environment["GRAFT_SCLEREID_QEMU"]) { return env }
        if let stored = usable(UserDefaults.standard.string(forKey: "graft.qemuPath")) { return stored }
        if let resource = Bundle.main.resourceURL {
            if let bundled = usable(resource.appendingPathComponent("qemu/qemu-system-x86_64").path) {
                return bundled
            }
        }
        return BinaryLocator.find("qemu-system-x86_64")
    }

    public static func isPrepared() -> Bool {
        guard hostBootFilesReady() else { return false }
        guard FileManager.default.fileExists(atPath: SclereidPaths.preparedMarkerURL.path) else { return false }
        return requiredRuntimeLibrariesPresent()
    }

    public static func hostBootFilesReady() -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: SclereidPaths.isoURL.path),
              fileManager.fileExists(atPath: SclereidPaths.kernelURL.path),
              fileManager.fileExists(atPath: SclereidPaths.initramfsURL.path),
              fileManager.isExecutableFile(atPath: SclereidPaths.guestBridgeURL.path) else {
            return false
        }
        // Rootfs symlinks are guest-absolute (e.g. /bin/sh -> /bin/busybox),
        // so check the real guest binary on the host rather than following
        // the symlink into the macOS filesystem.
        let busybox = SclereidPaths.rootfsDirectory.appendingPathComponent("bin/busybox")
        return fileManager.isExecutableFile(atPath: busybox.path)
    }

    public static func requiredRuntimeLibrariesPresent() -> Bool {
        let root = SclereidPaths.rootfsDirectory
        let fileManager = FileManager.default
        let candidates = [
            root.appendingPathComponent("usr/lib/libwayland-client.so.0").path,
            root.appendingPathComponent("usr/lib/libwayland-server.so.0").path,
            root.appendingPathComponent("usr/lib/libxkbcommon.so.0").path,
            root.appendingPathComponent("usr/lib/libffi.so.8").path
        ]
        guard candidates.allSatisfy({ fileManager.fileExists(atPath: $0) }) else { return false }
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(
            atPath: root.appendingPathComponent("usr/share/X11/xkb").path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }

    public static func prepare(progress: @escaping Progress = { _ in }, qemuPath: String? = nil) async throws {
        try SclereidPaths.prepareDirectories()
        let lockFD = open(SclereidPaths.supportDirectory.appendingPathComponent("prepare.lock").path, O_CREAT | O_RDWR, 0o600)
        if lockFD >= 0 {
            flock(lockFD, LOCK_EX)
        }
        defer {
            if lockFD >= 0 {
                flock(lockFD, LOCK_UN)
                close(lockFD)
            }
        }

        if isPrepared() {
            progress("Sclereid 运行环境已就绪")
            return
        }

        try await ensureHostFiles(progress: progress)

        if !requiredRuntimeLibrariesPresent() {
            progress("初始化 Alpine 用户空间运行时包…")
            try makeRootfsWritable()
            guard let qemu = resolveQEMU(preferred: qemuPath) else {
                throw GraftError.missingRuntime("未找到 qemu-system-x86_64。可在设置中指定 QEMU 可执行文件路径。")
            }
            let resources = SclereidResources(cpuCount: 2, memoryGB: 2)
            let vm = try SclereidVM(resources: resources, qemuPath: qemu, networkEnabled: true)
            do {
                try await Task.detached(priority: .userInitiated) {
                    defer { vm.stop() }
                    try vm.start(progress: { progress($0) })
                    let script = """
                    export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
                    apk update && apk add --no-chown --no-cache \(ShellQuote.join(SclereidConstants.guestRuntimePackages))
                    """
                    let command = "chroot /graft /bin/sh -c \(ShellQuote.quote(script)) < /dev/null"
                    let result = try vm.runGuestShell(command, timeout: 1800)
                    guard result.exitCode == 0 else {
                        throw ProvisionError.message("安装来宾运行时包失败（rc=\(result.exitCode)）：\n\(result.output.suffix(1600))")
                    }
                }.value
            } catch {
                throw error
            }
            try makeRootfsWritable()
            guard requiredRuntimeLibrariesPresent() else {
                throw GraftError.runtimeNotPrepared("Alpine 运行时包安装后仍缺少 Wayland/XKB 库")
            }
        }

        let marker = "ready\n"
        try marker.write(to: SclereidPaths.preparedMarkerURL, atomically: true, encoding: .utf8)
        progress("Sclereid 运行环境已就绪")
    }

    public static func ensurePrepared(progress: @escaping Progress = { _ in }, qemuPath: String? = nil) async throws {
        if !isPrepared() {
            try await prepare(progress: progress, qemuPath: qemuPath)
        }
    }

    // MARK: - Host image files

    private static func hostTarExecutable() -> String {
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/tar") { return "/usr/bin/tar" }
        return BinaryLocator.find("bsdtar") ?? BinaryLocator.find("tar") ?? "/usr/bin/tar"
    }

    private static func ensureHostFiles(progress: @escaping Progress) async throws {
        try SclereidPaths.prepareDirectories()
        try await ensureDownloaded(
            urls: SclereidConstants.isoDownloadURLs,
            destination: SclereidPaths.isoURL,
            expectedSHA256: SclereidConstants.isoSHA256,
            label: "下载 Alpine 来宾镜像（约 270 MB）",
            progress: progress
        )
        try await ensureDownloaded(
            urls: SclereidConstants.minirootfsDownloadURLs,
            destination: SclereidPaths.minirootfsURL,
            expectedSHA256: SclereidConstants.minirootfsSHA256,
            label: "下载 Alpine 基础用户空间",
            progress: progress
        )
        try await extractKernelIfNeeded(progress: progress)
        try await extractRootfsIfNeeded(progress: progress)
        try configureRootfsIfNeeded(progress: progress)
        try makeRootfsWritable()
    }

    private static func ensureDownloaded(
        urls: [URL],
        destination: URL,
        expectedSHA256: String,
        label: String,
        progress: @escaping Progress
    ) async throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            if let digest = try? sha256(of: destination), digest == expectedSHA256 {
                return
            }
            try? fileManager.removeItem(at: destination)
        }
        progress("\(label)…")
        let curl = BinaryLocator.find("curl") ?? "/usr/bin/curl"
        let temporary = destination.appendingPathExtension("download")
        var lastError = ""
        for url in urls {
            try? fileManager.removeItem(at: temporary)
            let result = try await ProcessRunner.shared.run(
                curl,
                [
                    "-fL", "--connect-timeout", "15", "--retry", "2", "--retry-delay", "2",
                    "--silent", "--show-error",
                    "-o", temporary.path,
                    url.absoluteString
                ],
                options: RunOptions(timeout: 1800)
            )
            guard result.succeeded else {
                lastError = "\(url.host ?? url.absoluteString)：\(result.combinedOutput.suffix(300))"
                continue
            }
            guard let digest = try? sha256(of: temporary), digest == expectedSHA256 else {
                let actual = (try? sha256(of: temporary)) ?? "unknown"
                try? fileManager.removeItem(at: temporary)
                throw GraftError.installFailed("\(destination.lastPathComponent) 校验值不匹配：\(actual)")
            }
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: temporary, to: destination)
            return
        }
        try? fileManager.removeItem(at: temporary)
        throw GraftError.installFailed("下载 \(destination.lastPathComponent) 失败：\(lastError)")
    }

    private static let selectedMirrorBase: String = {
        if let override = ProcessInfo.processInfo.environment["GRAFT_ALPINE_MIRROR"], !override.isEmpty {
            return override.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        for base in SclereidConstants.alpineMirrorBases {
            if let url = URL(string: "\(base)/\(SclereidConstants.alpineBranch)/main/x86_64/APKINDEX.tar.gz") {
                let probe = Process()
                probe.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                probe.arguments = ["-fsS", "--connect-timeout", "3", "--max-time", "6", "-o", "/dev/null", url.absoluteString]
                probe.standardOutput = FileHandle.nullDevice
                probe.standardError = FileHandle.nullDevice
                if (try? probe.run()) != nil {
                    probe.waitUntilExit()
                    if probe.terminationStatus == 0 {
                        return base
                    }
                }
            }
        }
        return SclereidConstants.alpineMirrorBases.last ?? "http://dl-cdn.alpinelinux.org/alpine"
    }()

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1 << 20) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func extractKernelIfNeeded(progress: Progress) async throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: SclereidPaths.kernelURL.path),
           fileManager.fileExists(atPath: SclereidPaths.initramfsURL.path) {
            return
        }
        progress("提取 Alpine 内核与 initramfs…")
        let staging = SclereidPaths.imagesDirectory
            .appendingPathComponent("isokernel-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        let result = try await ProcessRunner.shared.run(
            hostTarExecutable(),
            [
                "-xf", SclereidPaths.isoURL.path,
                "-C", staging.path,
                "boot/vmlinuz-lts", "boot/initramfs-lts"
            ],
            options: RunOptions(timeout: 180)
        )
        guard result.succeeded else {
            throw GraftError.installFailed("从 ISO 提取内核失败：\(result.combinedOutput.suffix(600))")
        }
        let kernelSource = staging.appendingPathComponent("boot/vmlinuz-lts")
        let initramfsSource = staging.appendingPathComponent("boot/initramfs-lts")
        guard fileManager.fileExists(atPath: kernelSource.path),
              fileManager.fileExists(atPath: initramfsSource.path) else {
            throw GraftError.installFailed("ISO 中未找到 boot/vmlinuz-lts 或 boot/initramfs-lts")
        }
        try? fileManager.removeItem(at: SclereidPaths.kernelURL)
        try? fileManager.removeItem(at: SclereidPaths.initramfsURL)
        try fileManager.moveItem(at: kernelSource, to: SclereidPaths.kernelURL)
        try fileManager.moveItem(at: initramfsSource, to: SclereidPaths.initramfsURL)
    }

    private static func extractRootfsIfNeeded(progress: Progress) async throws {
        let fileManager = FileManager.default
        let extractedMarker = SclereidPaths.rootfsDirectory.appendingPathComponent(".graft-extracted")
        let busybox = SclereidPaths.rootfsDirectory.appendingPathComponent("bin/busybox")
        if fileManager.fileExists(atPath: extractedMarker.path),
           fileManager.fileExists(atPath: busybox.path) {
            return
        }
        progress("解压 Alpine 基础用户空间…")
        if fileManager.fileExists(atPath: SclereidPaths.rootfsDirectory.path) {
            try fileManager.removeItem(at: SclereidPaths.rootfsDirectory)
        }
        try fileManager.createDirectory(at: SclereidPaths.rootfsDirectory, withIntermediateDirectories: true)
        let result = try await ProcessRunner.shared.run(
            hostTarExecutable(),
            ["-xzf", SclereidPaths.minirootfsURL.path, "-C", SclereidPaths.rootfsDirectory.path],
            options: RunOptions(timeout: 300)
        )
        guard result.succeeded else {
            throw GraftError.installFailed("解压 Alpine minirootfs 失败：\(result.combinedOutput.suffix(600))")
        }
        guard fileManager.fileExists(atPath: busybox.path) else {
            throw GraftError.installFailed("解压后的用户空间缺少 /bin/busybox")
        }
        try Data("extracted\n".utf8).write(to: extractedMarker, options: .atomic)
    }

    private static func configureRootfsIfNeeded(progress: Progress) throws {
        let fileManager = FileManager.default
        let root = SclereidPaths.rootfsDirectory
        let directories = [
            "opt/graft/local", "home/graft", "var/log", "var/cache/apk",
            "mnt", "proc", "sys", "dev", "tmp/m2", "run", "root"
        ]
        for directory in directories {
            try fileManager.createDirectory(
                at: root.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }

        let repositories = SclereidConstants.apkRepositories(mirrorBase: selectedMirrorBase).joined(separator: "\n") + "\n"
        let repositoriesURL = root.appendingPathComponent("etc/apk/repositories")
        let currentRepositories = (try? String(contentsOf: repositoriesURL, encoding: .utf8)) ?? ""
        if currentRepositories != repositories {
            try fileManager.createDirectory(at: repositoriesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try repositories.write(to: repositoriesURL, atomically: true, encoding: .utf8)
        }

        let resolveURL = root.appendingPathComponent("etc/resolv.conf")
        try? fileManager.createDirectory(at: resolveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "nameserver 10.0.2.3\n".write(to: resolveURL, atomically: true, encoding: .utf8)

        guard let bundled = SclereidPaths.bundledBridgeURL else {
            throw GraftError.runtimeNotPrepared("Graft 安装包中缺少 Sclereid 来宾桥资源")
        }
        let destination = SclereidPaths.guestBridgeURL
        let needsCopy: Bool
        if !fileManager.isExecutableFile(atPath: destination.path) {
            needsCopy = true
        } else {
            let bundledData = try Data(contentsOf: bundled)
            let existingData = try Data(contentsOf: destination)
            needsCopy = bundledData != existingData
        }
        if needsCopy {
            progress("安装 Sclereid 来宾桥…")
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fileManager.removeItem(at: destination)
            try fileManager.copyItem(at: bundled, to: destination)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        }
    }

    /// The 9p `security_model=none` mount exposes host-owned files to guest
    /// root. Making directories writable and files read/write (preserving
    /// execute bits) lets `apk` and guest applications operate normally.
    public static func makeRootfsWritable() throws {
        let fileManager = FileManager.default
        let root = SclereidPaths.rootfsDirectory
        guard fileManager.fileExists(atPath: root.path) else { return }
        func apply(_ url: URL) {
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  let type = attributes[.type] as? FileAttributeType,
                  type != .typeSymbolicLink else { return }
            let current = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
            let updated: UInt16 = type == .typeDirectory ? 0o777 : (current | 0o666)
            try? fileManager.setAttributes([.posixPermissions: updated], ofItemAtPath: url.path)
        }
        apply(root)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        if let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys, options: []) {
            for case let url as URL in enumerator {
                apply(url)
            }
        }
    }

    // MARK: - Package and source operations

    private static func withBootedVM<T>(
        resources: SclereidResources,
        qemuPath: String?,
        progress: @escaping Progress,
        operation: @escaping @Sendable (SclereidVM) throws -> T
    ) async throws -> T {
        guard let qemu = resolveQEMU(preferred: qemuPath) else {
            throw GraftError.missingRuntime("未找到 qemu-system-x86_64")
        }
        let vm = try SclereidVM(resources: resources, qemuPath: qemu, networkEnabled: true)
        return try await Task.detached(priority: .userInitiated) {
            defer { vm.stop() }
            try vm.start(progress: progress)
            return try operation(vm)
        }.value
    }

    public static func installPackages(
        _ packages: [String],
        resources: SclereidResources,
        qemuPath: String? = nil,
        progress: @escaping Progress = { _ in }
    ) async throws {
        let cleaned = packages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        try await ensurePrepared(progress: progress, qemuPath: qemuPath)
        try makeRootfsWritable()
        progress("安装软件包：\(cleaned.joined(separator: " "))")
        let script = """
        export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        apk update && apk add --no-chown --no-cache \(ShellQuote.join(cleaned))
        """
        let command = "chroot /graft /bin/sh -c \(ShellQuote.quote(script)) < /dev/null"
        let result = try await withBootedVM(resources: resources, qemuPath: qemuPath, progress: progress) { vm in
            try vm.runGuestShell(command, timeout: 2400)
        }
        try makeRootfsWritable()
        guard result.exitCode == 0 else {
            throw GraftError.installFailed("apk 安装失败（rc=\(result.exitCode)）：\n\(result.output.suffix(1600))")
        }
    }

    public static func uninstallPackages(
        _ packages: [String],
        resources: SclereidResources,
        qemuPath: String? = nil,
        progress: @escaping Progress = { _ in }
    ) async throws {
        let cleaned = packages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        try await ensurePrepared(progress: progress, qemuPath: qemuPath)
        try makeRootfsWritable()
        progress("移除软件包：\(cleaned.joined(separator: " "))")
        let script = """
        export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        apk del \(ShellQuote.join(cleaned))
        """
        let command = "chroot /graft /bin/sh -c \(ShellQuote.quote(script)) < /dev/null"
        let result = try await withBootedVM(resources: resources, qemuPath: qemuPath, progress: progress) { vm in
            try vm.runGuestShell(command, timeout: 1200)
        }
        try makeRootfsWritable()
        guard result.exitCode == 0 else {
            throw GraftError.installFailed("apk 卸载失败（rc=\(result.exitCode)）：\n\(result.output.suffix(1200))")
        }
    }

    public static func installLocalPackage(
        at packageURL: URL,
        resources: SclereidResources,
        qemuPath: String? = nil,
        progress: @escaping Progress = { _ in }
    ) async throws {
        try await ensurePrepared(progress: progress, qemuPath: qemuPath)
        try makeRootfsWritable()
        let fileManager = FileManager.default
        let safeName = packageURL.lastPathComponent.replacingOccurrences(of: "/", with: "-")
        let localDirectory = SclereidPaths.rootfsDirectory.appendingPathComponent("opt/graft/local", isDirectory: true)
        try fileManager.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        let staged = localDirectory.appendingPathComponent(safeName)
        try? fileManager.removeItem(at: staged)
        try fileManager.copyItem(at: packageURL, to: staged)
        let guestPath = "/opt/graft/local/\(safeName)"
        progress("安装本地 APK：\(safeName)")
        do {
            let script = """
            export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
            apk add --no-chown --no-cache --allow-untrusted \(ShellQuote.quote(guestPath))
            """
            let command = "chroot /graft /bin/sh -c \(ShellQuote.quote(script)) < /dev/null"
            let result = try await withBootedVM(resources: resources, qemuPath: qemuPath, progress: progress) { vm in
                try vm.runGuestShell(command, timeout: 1200)
            }
            try makeRootfsWritable()
            guard result.exitCode == 0 else {
                throw GraftError.installFailed("本地 APK 安装失败（rc=\(result.exitCode)）：\n\(result.output.suffix(1400))")
            }
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
        try? fileManager.removeItem(at: staged)
    }

    public static func runSourceInstall(
        command: String,
        installBuildDependencies: Bool,
        resources: SclereidResources,
        qemuPath: String? = nil,
        progress: @escaping Progress = { _ in }
    ) async throws {
        try await ensurePrepared(progress: progress, qemuPath: qemuPath)
        try makeRootfsWritable()
        let fileManager = FileManager.default
        let localDirectory = SclereidPaths.rootfsDirectory.appendingPathComponent("opt/graft/local", isDirectory: true)
        try fileManager.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        let scriptName = "source-\(UUID().uuidString).sh"
        let scriptURL = localDirectory.appendingPathComponent(scriptName)
        let body = "#!/bin/sh\nset -e\n\(command)\n"
        try body.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let guestPath = "/opt/graft/local/\(scriptName)"
        do {
            progress("在来宾环境中运行源码安装命令…")
            let buildStep = installBuildDependencies
                ? "apk update && apk add --no-chown --no-cache \(ShellQuote.join(SclereidConstants.guestBuildPackages))"
                : ""
            let script = """
            export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
            \(buildStep.isEmpty ? "" : buildStep + " || exit $?")
            yes | /bin/sh -e \(ShellQuote.quote(guestPath))
            """
            let commandLine = "chroot /graft /bin/sh -c \(ShellQuote.quote(script)) < /dev/null"
            let result = try await withBootedVM(resources: resources, qemuPath: qemuPath, progress: progress) { vm in
                try vm.runGuestShell(commandLine, timeout: 3600)
            }
            try makeRootfsWritable()
            guard result.exitCode == 0 else {
                throw GraftError.installFailed("源码安装失败（rc=\(result.exitCode)）：\n\(result.output.suffix(1600))")
            }
        } catch {
            try? fileManager.removeItem(at: scriptURL)
            throw error
        }
        try? fileManager.removeItem(at: scriptURL)
    }

    // MARK: - Desktop entries and icons (host-side, no VM required)

    public static func listDesktopEntries() throws -> [DesktopEntry] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: SclereidPaths.rootfsDirectory.path) else { return [] }
        let roots = [
            SclereidPaths.rootfsDirectory.appendingPathComponent("usr/share/applications", isDirectory: true),
            SclereidPaths.rootfsDirectory.appendingPathComponent("usr/local/share/applications", isDirectory: true)
        ]
        var entries: [DesktopEntry] = []
        var seenPaths = Set<String>()
        for root in roots where fileManager.fileExists(atPath: root.path) {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension == "desktop" else { continue }
                guard let guestPath = SclereidPaths.guestPath(forHostURL: url) else { continue }
                guard seenPaths.insert(guestPath).inserted else { continue }
                guard let contents = try? String(contentsOf: url, encoding: .utf8) else { continue }
                if let entry = DesktopEntryParser.parse(contents: contents, filePath: guestPath),
                   !entry.hidden, !entry.noDisplay {
                    entries.append(entry)
                }
            }
        }
        return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func readIcon(for entry: DesktopEntry) -> IconAsset? {
        guard let rawIcon = entry.iconName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawIcon.isEmpty else {
            return nil
        }
        let fileManager = FileManager.default
        if rawIcon.hasPrefix("/") {
            guard let url = SclereidPaths.hostURL(forGuestPath: rawIcon),
                  let data = try? Data(contentsOf: url) else { return nil }
            return IconAsset(data: data, fileExtension: url.pathExtension)
        }

        var iconName = rawIcon
        var explicitExtension: String?
        if let dot = iconName.lastIndex(of: ".") {
            let ext = String(iconName[iconName.index(after: dot)...]).lowercased()
            if ["png", "svg", "svgz", "xpm"].contains(ext) {
                explicitExtension = ext
                iconName = String(iconName[..<dot])
            }
        }

        let candidates: [String] = ["png", "svg", "xpm"].filter { ext in
            guard let explicitExtension else { return true }
            return ext == explicitExtension
        }
        let preferredSizes = ["256x256", "128x128", "scalable", "64x64", "48x48", "32x32"]
        let root = SclereidPaths.rootfsDirectory
        for size in preferredSizes {
            for ext in candidates {
                let direct = root.appendingPathComponent("usr/share/icons/hicolor/\(size)/apps/\(iconName).\(ext)")
                if fileManager.fileExists(atPath: direct.path), let data = try? Data(contentsOf: direct) {
                    return IconAsset(data: data, fileExtension: ext)
                }
            }
        }
        for ext in candidates {
            let pixmap = root.appendingPathComponent("usr/share/pixmaps/\(iconName).\(ext)")
            if fileManager.fileExists(atPath: pixmap.path), let data = try? Data(contentsOf: pixmap) {
                return IconAsset(data: data, fileExtension: ext)
            }
        }

        let iconsRoot = root.appendingPathComponent("usr/share/icons", isDirectory: true)
        if let enumerator = fileManager.enumerator(at: iconsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                let stem = url.deletingPathExtension().lastPathComponent
                guard stem == iconName, candidates.contains(url.pathExtension.lowercased()) else { continue }
                if let data = try? Data(contentsOf: url) {
                    return IconAsset(data: data, fileExtension: url.pathExtension)
                }
            }
        }
        return nil
    }
}
