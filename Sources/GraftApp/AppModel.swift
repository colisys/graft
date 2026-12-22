import Foundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import GraftCore

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    private static let welcomeDefaultsKey = "graft.didShowWelcome"

    let log: LogStore
    let environment: EnvironmentManager
    let wrapperGenerator: AppWrapperGenerator

    static let defaultSourceCommand = """
    # 在来宾根文件系统的 /home/graft 下执行；需要从源码构建时安装 build-base。
    # 示例：
    # git clone https://example.com/project.git
    # cd project
    # ./configure --prefix=/usr/local
    # make -j"$(nproc)"
    # make install
    """

    @Published private(set) var presets: [PresetApp] = PresetCatalog.all
    @Published private(set) var wrappedApps: [WrappedApp] = []
    @Published private(set) var desktopEntries: [DesktopEntry] = []
    @Published private(set) var installations: [InstalledApplication] = []
    @Published var customPackage = ""
    @Published var sourceCommand = AppModel.defaultSourceCommand
    @Published var installBuildTools = true
    @Published private(set) var isBusy = false
    @Published private(set) var busyMessage: String?
    @Published private(set) var toast: String?
    private var toastTask: Task<Void, Never>?
    @Published private(set) var isActionPending = false
    @Published var errorMessage: String?
    @Published var showingError = false

    var shouldOfferRuntimeRecovery: Bool {
        let text = (errorMessage ?? "").lowercased()
        return text.contains("qemu")
            || text.contains("sclereid")
            || text.contains("alpine")
            || text.contains("来宾")
            || text.contains("运行环境")
    }

    private var managementWindow: NSWindow?
    private var managementWindowDelegate: ManagementWindowDelegate?

    // MARK: - Lifecycle

    init() {
        let logStore = LogStore()
        self.log = logStore
        self.environment = EnvironmentManager(log: logStore)
        self.wrapperGenerator = AppWrapperGenerator(log: logStore)
        self.wrappedApps = AppWrapperGenerator.scanWrappedApps()
        self.installations = InstallationRegistry.shared.all()

        logStore.append(
            "Graft 已启动 · Sclereid · \(HostArchitecture.current.displayName) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            level: .success
        )
        Task { await self.bootstrap() }
    }

    private func bootstrap() async {
        await considerShowingManagementWindow()
        await environment.refresh()
        reloadLegacyMigration()
        reloadGuestApps()
        backfillInstallations()
        upgradeLauncherScripts()
    }

    private func reloadLegacyMigration() {
        let configuration = launcherConfiguration
        var changed = false
        for app in AppWrapperGenerator.scanWrappedApps() {
            if wrapperGenerator.migrateLegacyWrapper(at: app.bundleURL, configuration: configuration) {
                changed = true
            }
        }
        wrappedApps = AppWrapperGenerator.scanWrappedApps()
        installations = InstallationRegistry.shared.all()
        if changed {
            log.append("已将旧版 .app 启动器迁移到 Sclereid 运行时", level: .success)
        }
    }

    private func upgradeLauncherScripts() {
        let configuration = launcherConfiguration
        for app in wrappedApps {
            guard let entry = desktopEntry(for: app) else { continue }
            _ = wrapperGenerator.upgradeLauncherScript(
                at: app.bundleURL,
                entry: entry,
                configuration: configuration
            )
        }
        wrappedApps = AppWrapperGenerator.scanWrappedApps()
    }

    private func backfillInstallations() {
        for app in wrappedApps {
            if let record = installations.first(where: { $0.bundlePath == app.bundleURL.path }) {
                if record.desktopFile == nil || record.presetID == nil {
                    InstallationRegistry.shared.upsert(InstalledApplication(
                        presetID: record.presetID ?? app.presetID,
                        name: record.name,
                        bundlePath: app.bundleURL.path,
                        desktopFile: record.desktopFile ?? app.desktopFile,
                        installedAt: record.installedAt
                    ))
                }
            } else {
                InstallationRegistry.shared.upsert(InstalledApplication(
                    presetID: app.presetID,
                    name: app.name,
                    bundlePath: app.bundleURL.path,
                    desktopFile: app.desktopFile
                ))
            }
        }
        installations = InstallationRegistry.shared.all()
    }

    var launcherConfiguration: LauncherConfiguration {
        let trimmed = environment.qemuPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return LauncherConfiguration(
            tools: environment.tools,
            resources: environment.resources,
            qemuPath: trimmed.isEmpty ? nil : trimmed
        )
    }

    private var qemuOverride: String? {
        let trimmed = environment.qemuPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Management window

    func showManagementWindow() {
        if managementWindow == nil {
            let root = ManagementView()
                .environmentObject(self)
                .environmentObject(environment)
                .environmentObject(log)
            let controller = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: controller)
            window.title = "Graft — Sclereid 应用管理"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 1120, height: 700))
            window.minSize = NSSize(width: 980, height: 620)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.backgroundColor = .windowBackgroundColor
            window.center()

            let delegate = ManagementWindowDelegate()
            delegate.onClose = { [weak self] in
                Task { @MainActor in
                    self?.managementWindowDidClose()
                }
            }
            window.delegate = delegate
            managementWindowDelegate = delegate
            managementWindow = window
        }

        if NSApp.activationPolicy() != .regular {
            _ = NSApp.setActivationPolicy(.regular)
            ensureMainMenuForRegularActivation()
        }

        NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        managementWindow?.makeKeyAndOrderFront(nil)
        managementWindow?.orderFrontRegardless()

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, let window = self.managementWindow else { return }
            NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    private func managementWindowDidClose() {
        if StatusBarVisibility.hasVisibleStatusItem() {
            _ = NSApp.setActivationPolicy(.accessory)
        }
    }

    func considerShowingManagementWindow() async {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let firstLaunch = !UserDefaults.standard.bool(forKey: Self.welcomeDefaultsKey)
        let statusItemVisible = StatusBarVisibility.hasVisibleStatusItem()
        guard firstLaunch || !statusItemVisible else { return }
        if !statusItemVisible {
            log.append(
                "未检测到可见的菜单栏图标（菜单栏可能已满，或被 Hidden Bar 等工具隐藏），已自动打开管理窗口。",
                level: .warning
            )
        }
        showManagementWindow()
        UserDefaults.standard.set(true, forKey: Self.welcomeDefaultsKey)
    }

    private func ensureMainMenuForRegularActivation() {
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "关于 Graft",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 Graft",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        NSApp.mainMenu = mainMenu
    }

    // MARK: - Refresh

    func refresh() async {
        await environment.refresh()
        reloadGuestApps()
        wrappedApps = AppWrapperGenerator.scanWrappedApps()
        installations = InstallationRegistry.shared.all()
    }

    private func reloadGuestApps() {
        desktopEntries = (try? SclereidProvisioner.listDesktopEntries()) ?? []
    }

    // MARK: - Runtime

    func prepareRuntime() async {
        await runBusy("正在准备 Sclereid 运行环境…") {
            let log = self.log
            try await SclereidProvisioner.prepare(
                progress: { message in log.append(message, level: .info) },
                qemuPath: self.qemuOverride
            )
            await self.environment.refresh()
            self.reloadGuestApps()
            self.showToast("Sclereid 运行环境已就绪")
        }
    }

    func notifySettingChanged(_ name: String) {
        log.append("已修改设置：\(name)", level: .info)
    }

    func applySettingsToWrappers() {
        let configuration = launcherConfiguration
        var changed = false
        for app in wrappedApps {
            guard let entry = desktopEntry(for: app) else { continue }
            if wrapperGenerator.upgradeLauncherScript(
                at: app.bundleURL,
                entry: entry,
                configuration: configuration
            ) {
                changed = true
            }
        }
        if changed {
            showToast("已更新已封装应用的启动配置")
        }
    }

    // MARK: - Presets and wrapping

    func matchesPreset(_ app: WrappedApp, _ preset: PresetApp) -> Bool {
        if app.presetID == preset.id { return true }
        let hints = preset.desktopHints.map { $0.lowercased() }.filter { !$0.isEmpty }
        let desktop = (app.desktopFile ?? "").lowercased()
        let name = app.name.lowercased()
        let exec = (app.exec ?? "").lowercased()
        return hints.contains { hint in
            desktop.contains(hint) || name.contains(hint) || exec.contains(hint)
        }
    }

    func wrappedApp(for preset: PresetApp) -> WrappedApp? {
        if let record = installationRecord(for: preset),
           let path = record.bundlePath,
           let app = wrappedApps.first(where: { $0.bundleURL.path == path }) {
            return app
        }
        return wrappedApps.first { matchesPreset($0, preset) }
    }

    func installationRecord(for preset: PresetApp) -> InstalledApplication? {
        installations.first { $0.presetID == preset.id }
    }

    func isPresetInstalled(_ preset: PresetApp) -> Bool {
        wrappedApp(for: preset) != nil
    }

    func wrappedApp(for entry: DesktopEntry) -> WrappedApp? {
        wrappedApps.first { app in
            app.desktopFile == entry.filePath
                || (app.desktopFile == nil && app.exec == entry.exec && app.name == entry.name)
        }
    }

    func desktopEntry(for app: WrappedApp) -> DesktopEntry? {
        if let desktopFile = app.desktopFile,
           let match = desktopEntries.first(where: { $0.filePath == desktopFile }) {
            return match
        }
        if let presetID = app.presetID, let preset = PresetCatalog.preset(for: presetID) {
            return desktopEntries.first { entry in
                preset.desktopHints.contains { hint in
                    let lower = hint.lowercased()
                    return entry.filePath.lowercased().contains(lower)
                        || entry.name.lowercased().contains(lower)
                        || entry.exec.lowercased().contains(lower)
                }
            }
        }
        if let exec = app.exec {
            return desktopEntries.first { $0.exec == exec }
        }
        return nil
    }

    private func desktopEntry(for preset: PresetApp) -> DesktopEntry? {
        desktopEntries.first { entry in
            let path = entry.filePath.lowercased()
            let name = entry.name.lowercased()
            let exec = entry.exec.lowercased()
            return preset.desktopHints.contains { hint in
                let h = hint.lowercased()
                return path.contains(h) || name.contains(h) || exec.contains(h)
            }
        }
    }

    func installPreset(_ preset: PresetApp) async {
        await runBusy("正在安装 \(preset.name)…") {
            let log = self.log
            try await SclereidProvisioner.installPackages(
                preset.packages,
                resources: self.environment.resources,
                qemuPath: self.qemuOverride,
                progress: { message in log.append(message, level: .info) }
            )
            await self.environment.refresh()
            self.reloadGuestApps()
            if let entry = self.desktopEntry(for: preset) {
                try await self.wrap(entry: entry, presetID: preset.id)
            } else {
                InstallationRegistry.shared.upsert(InstalledApplication(
                    presetID: preset.id,
                    name: preset.name
                ))
                self.installations = InstallationRegistry.shared.all()
                self.log.append(
                    "已安装 \(preset.name) 的软件包，但未在来宾中发现对应的 .desktop 条目；可在「来宾应用」中手动封装。",
                    level: .warning
                )
            }
            await self.environment.refresh()
            self.showToast("已安装 \(preset.name)")
        }
    }

    func wrapDesktopEntry(_ entry: DesktopEntry) async {
        await runBusy("正在封装 \(entry.name)…") {
            try await self.wrap(entry: entry, presetID: nil)
            self.showToast("已封装 \(entry.name)")
        }
    }

    private func wrap(entry: DesktopEntry, presetID: String?) async throws {
        let icon = SclereidProvisioner.readIcon(for: entry)
        var configuration = launcherConfiguration
        configuration.presetID = presetID
        let app = try await wrapperGenerator.generate(entry: entry, icon: icon, configuration: configuration)
        InstallationRegistry.shared.upsert(InstalledApplication(
            presetID: presetID,
            name: entry.name,
            bundlePath: app.bundleURL.path,
            desktopFile: entry.filePath
        ))
        wrappedApps = AppWrapperGenerator.scanWrappedApps()
        installations = InstallationRegistry.shared.all()
    }

    // MARK: - Custom installation

    func installCustomPackage() async {
        let packages = customPackage
            .split { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "," }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !packages.isEmpty else { return }
        await runBusy("正在安装软件包…") {
            let log = self.log
            try await SclereidProvisioner.installPackages(
                packages,
                resources: self.environment.resources,
                qemuPath: self.qemuOverride,
                progress: { message in log.append(message, level: .info) }
            )
            await self.environment.refresh()
            self.reloadGuestApps()
            self.customPackage = ""
            self.showToast("软件包安装完成")
        }
    }

    func installLocalPackage() async {
        let panel = NSOpenPanel()
        panel.title = "选择 Alpine APK 包"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let apkType = UTType(filenameExtension: "apk") {
            panel.allowedContentTypes = [apkType, .data]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await runBusy("正在安装本地 APK…") {
            let log = self.log
            try await SclereidProvisioner.installLocalPackage(
                at: url,
                resources: self.environment.resources,
                qemuPath: self.qemuOverride,
                progress: { message in log.append(message, level: .info) }
            )
            await self.environment.refresh()
            self.reloadGuestApps()
            self.showToast("已安装 \(url.lastPathComponent)")
        }
    }

    func runSourceInstall() async {
        let command = sourceCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        await runBusy("正在来宾中执行源码安装…") {
            let log = self.log
            try await SclereidProvisioner.runSourceInstall(
                command: command,
                installBuildDependencies: self.installBuildTools,
                resources: self.environment.resources,
                qemuPath: self.qemuOverride,
                progress: { message in log.append(message, level: .info) }
            )
            await self.environment.refresh()
            self.reloadGuestApps()
            self.showToast("源码安装命令已执行完成")
        }
    }

    // MARK: - Wrapped app actions

    func launch(_ app: WrappedApp) {
        guard FileManager.default.fileExists(atPath: app.bundleURL.path) else {
            showError(GraftError.sessionFailed("应用包不存在：\(app.bundleURL.path)"))
            return
        }
        if !NSWorkspace.shared.open(app.bundleURL) {
            showError(GraftError.sessionFailed("无法打开 \(app.name)"))
        }
    }

    func revealInFinder(_ app: WrappedApp) {
        NSWorkspace.shared.activateFileViewerSelecting([app.bundleURL])
    }

    func removeWrappedApp(_ app: WrappedApp) async {
        do {
            var resulting: NSURL?
            try FileManager.default.trashItem(at: app.bundleURL, resultingItemURL: &resulting)
            if let record = installations.first(where: { $0.bundlePath == app.bundleURL.path }) {
                InstallationRegistry.shared.remove(id: record.id)
            }
            wrappedApps = AppWrapperGenerator.scanWrappedApps()
            installations = InstallationRegistry.shared.all()
            showToast("已将 \(app.name) 快捷方式移到废纸篓")
        } catch {
            showError(error)
        }
    }

    func openRuntimeDirectory() {
        do {
            try SclereidPaths.prepareDirectories()
            NSWorkspace.shared.open(SclereidPaths.supportDirectory)
        } catch {
            showError(error)
        }
    }

    // MARK: - Diagnostics

    func clearLogs() {
        log.clear()
    }

    func exportLogs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "graft-logs.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try log.exportText().write(to: url, atomically: true, encoding: .utf8)
            showToast("日志已导出")
        } catch {
            showError(error)
        }
    }

    func showError(_ error: Error) {
        log.append(error.localizedDescription, level: .error)
        errorMessage = error.localizedDescription
        showingError = true
    }

    func dismissError() {
        showingError = false
        errorMessage = nil
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func runBusy(_ message: String, _ operation: @escaping @MainActor () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        busyMessage = message
        defer {
            isBusy = false
            busyMessage = nil
        }
        do {
            try await operation()
        } catch {
            showError(error)
        }
    }
}
