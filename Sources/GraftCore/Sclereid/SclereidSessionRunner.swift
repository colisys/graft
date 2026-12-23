import Foundation
import AppKit

/// Drives one Sclereid application session end to end: VM boot, bridge
/// handshake, native windows and cleanup on exit or link loss.
@MainActor
public final class SclereidSessionRunner {
    public let configuration: SclereidSessionConfiguration
    public let log: LogStore
    public var onFinish: ((Int32, Error?) -> Void)?

    /// Private bytes only; no access to NSPasteboard.general or automatic synchronization.
    public var onClipboardExport: ((UInt32, Data) -> Void)?
    public let privateClipboard: Bool

    public func readPrivateClipboard(surface: UInt32) throws {
        try sendClipboard(.clipboardRead(surface: surface))
    }

    public func importPrivateClipboard(surface: UInt32, text: Data) throws {
        try sendClipboard(.clipboardImport(surface: surface, text: text))
    }

    private func sendClipboard(_ command: SclereidHostCommand) throws {
        guard privateClipboard, let session else { throw GraftError.sessionFailed("私有剪贴板未启用或会话未启动") }
        try session.send(command)
    }

    private var vm: SclereidVM?
    private var session: SclereidSession?
    private var windowHost: SclereidWindowHost?
    private var markerURL: URL?
    private var emptyTimer: Task<Void, Never>?
    private var surfaceCount = 0
    private var pendingExit: Int32?
    private var stopSent = false
    private var finishing = false
    private var startTask: Task<Void, Never>?

    public init(configuration: SclereidSessionConfiguration, log: LogStore = LogStore(), privateClipboard: Bool = false) {
        self.privateClipboard = privateClipboard
        self.configuration = configuration
        self.log = log
    }

    public func start(qemuPath: String? = nil) {
        guard !finishing, startTask == nil else { return }
        startTask = Task { [weak self] in
            await self?.run(qemuPath: qemuPath)
        }
    }

    public func stop() {
        finish(exitCode: 0, error: nil)
    }

    private func run(qemuPath: String?) async {
        let configuration = self.configuration
        let log = self.log
        do {
            let preferredQEMU = qemuPath ?? configuration.qemuPath
            log.append("准备 Sclereid 会话：\(configuration.appName)", level: .info)
            try await SclereidProvisioner.prepare(
                progress: { [log] message in log.append(message, level: .info) },
                qemuPath: preferredQEMU
            )
            try Task.checkCancellation()
            guard let qemu = SclereidProvisioner.resolveQEMU(preferred: preferredQEMU) else {
                throw GraftError.missingRuntime("未找到 qemu-system-x86_64")
            }

            let vm = try SclereidVM(
                resources: configuration.resources,
                qemuPath: qemu,
                networkEnabled: true,
                outputScale: configuration.outputScale,
                log: log
            )
            self.vm = vm
            markerURL = SessionRegistry.createMarker(
                id: "sclereid-\(configuration.sessionID)",
                appName: configuration.appName,
                runtimeIdentifier: GraftConstants.runtimeName,
                sessionDirectory: vm.workDirectory.path
            )

            try await Task.detached(priority: .userInitiated) {
                try vm.start(progress: { message in log.append(message, level: .command) })
            }.value

            try Task.checkCancellation()
            let privateClipboard = self.privateClipboard
            let session = try SclereidSession(
                framePortPath: vm.framePortPath,
                regionURL: vm.regionURL,
                generation: vm.generation,
                lane: .keyboard, privateClipboard: privateClipboard
            )
            self.session = session
            try session.connect(timeout: 15)

            let host = SclereidWindowHost(session: session, appName: configuration.appName)
            self.windowHost = host
            host.onFailure = { [weak self] error in self?.handleFailure(error) }
            host.onDone = { [weak self] in
                guard let self else { return }
                guard self.stopSent else {
                    self.handleFailure(GraftError.sessionFailed("来宾桥提前结束"))
                    return
                }
                self.finish(exitCode: self.pendingExit ?? 0, error: nil)
            }
            host.onClipboardExport = { [weak self] surface, text in
                self?.onClipboardExport?(surface, text)
            }
            host.onSurfaceCountChanged = { [weak self] count in
                self?.surfaceCount = count
                if count > 0, self?.pendingExit == nil {
                    self?.emptyTimer?.cancel()
                    self?.emptyTimer = nil
                }
            }
            host.onAllSurfacesClosed = { [weak self] in
                self?.scheduleEmptyFinish()
            }
            session.onEvent = { [weak self] event in
                DispatchQueue.main.async {
                    self?.windowHost?.handle(event)
                }
            }
            session.onDisconnect = { [weak self] error in
                DispatchQueue.main.async {
                    self?.handleDisconnect(error)
                }
            }

            session.startHandshake()
            let outputScale = configuration.outputScale
            try await Task.detached(priority: .userInitiated) {
                try vm.startBridge(generation: vm.generation, outputScale: outputScale, privateClipboard: privateClipboard)
                try session.waitForHandshake(timeout: 20)
            }.value

            try Task.checkCancellation()
            vm.onAppExit = { [weak self] code in
                DispatchQueue.main.async {
                    self?.handleAppExit(code)
                }
            }
            let launchTokens = configuration.launchTokens
            try await Task.detached(priority: .userInitiated) {
                try vm.launchApp(tokens: launchTokens)
            }.value
            try Task.checkCancellation()
            log.append("已启动 \(configuration.appName)", level: .success)
        } catch {
            handleFailure(error)
        }
    }

    private func handleFailure(_ error: Error) {
        guard !finishing else { return }
        log.append(error.localizedDescription, level: .error)
        if let appLog = vm?.appLogHostURL, let text = try? String(contentsOf: appLog, encoding: .utf8) {
            let tail = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                log.append("应用日志：\(tail.suffix(1200))", level: .warning)
            }
        }
        if let bridgeLog = vm?.bridgeLogHostURL, let text = try? String(contentsOf: bridgeLog, encoding: .utf8) {
            let tail = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                log.append("来宾桥日志：\(tail.suffix(1200))", level: .warning)
            }
        }
        finish(exitCode: 1, error: error)
    }

    private func handleDisconnect(_ error: Error?) {
        guard !finishing else { return }
        if let error {
            log.append("Sclereid 会话连接中断：\(error.localizedDescription)", level: .warning)
        } else {
            log.append("Sclereid 会话连接已关闭", level: .info)
        }
        finish(exitCode: 1, error: error)
    }

    private func handleAppExit(_ code: Int32) {
        guard !finishing else { return }
        let status = code == 0 ? "正常退出" : "退出码 \(code)"
        log.append("\(configuration.appName) \(status)", level: code == 0 ? .info : .warning)
        pendingExit = code
        scheduleEmptyFinish()
    }

    private func scheduleEmptyFinish() {
        guard !finishing, !stopSent else { return }
        emptyTimer?.cancel()
        emptyTimer = Task { [weak self] in
            if self?.pendingExit == nil || self?.surfaceCount != 0 {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
            guard let self, !Task.isCancelled, !self.finishing, let session = self.session else { return }
            guard self.surfaceCount == 0 else {
                if let code = self.pendingExit { self.finish(exitCode: code, error: nil) }
                return
            }
            self.stopSent = true
            self.pendingExit = self.pendingExit ?? 0
            do { try session.send(.stop) } catch { self.handleFailure(error); return }
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            self.handleFailure(GraftError.sessionFailed("等待来宾桥 DONE 超时"))
        }
    }

    private func finish(exitCode: Int32, error: Error?) {
        guard !finishing else { return }
        finishing = true
        emptyTimer?.cancel()
        emptyTimer = nil
        startTask?.cancel()
        startTask = nil

        let host = windowHost
        windowHost = nil
        let session = self.session
        self.session = nil
        let vm = self.vm
        self.vm = nil
        let marker = markerURL
        markerURL = nil
        let callback = onFinish

        host?.closeAll()
        session?.stop()

        DispatchQueue.global(qos: .userInitiated).async {
            vm?.stop()
            if let marker {
                SessionRegistry.removeMarker(at: marker)
            }
            DispatchQueue.main.async {
                callback?(exitCode, error)
            }
        }
    }
}
