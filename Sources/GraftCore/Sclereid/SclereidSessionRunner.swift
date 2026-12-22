import Foundation
import AppKit

/// Drives one Sclereid application session end to end: VM boot, bridge
/// handshake, native windows and cleanup on exit or link loss.
@MainActor
public final class SclereidSessionRunner {
    public let configuration: SclereidSessionConfiguration
    public let log: LogStore
    public var onFinish: ((Int32, Error?) -> Void)?

    private var vm: SclereidVM?
    private var session: SclereidSession?
    private var windowHost: SclereidWindowHost?
    private var markerURL: URL?
    private var emptyTimer: Timer?
    private var surfaceCount = 0
    private var appExited = false
    private var finishing = false
    private var startTask: Task<Void, Never>?

    public init(configuration: SclereidSessionConfiguration, log: LogStore = LogStore()) {
        self.configuration = configuration
        self.log = log
    }

    public func start(qemuPath: String? = nil) {
        guard startTask == nil else { return }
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

            let session = try SclereidSession(
                framePortPath: vm.framePortPath,
                regionURL: vm.regionURL,
                generation: vm.generation,
                lane: .keyboard
            )
            self.session = session
            try session.connect(timeout: 15)

            let host = SclereidWindowHost(session: session, appName: configuration.appName)
            self.windowHost = host
            host.onSurfaceCountChanged = { [weak self] count in
                self?.surfaceCount = count
                if count > 0 {
                    self?.emptyTimer?.invalidate()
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
                try vm.startBridge(generation: vm.generation, outputScale: outputScale)
                try session.waitForHandshake(timeout: 20)
            }.value

            vm.onAppExit = { [weak self] code in
                DispatchQueue.main.async {
                    self?.handleAppExit(code)
                }
            }
            let launchTokens = configuration.launchTokens
            try await Task.detached(priority: .userInitiated) {
                try vm.launchApp(tokens: launchTokens)
            }.value
            log.append("已启动 \(configuration.appName)", level: .success)
        } catch {
            handleFailure(error)
        }
    }

    private func handleFailure(_ error: Error) {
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
        appExited = true
        let status = code == 0 ? "正常退出" : "退出码 \(code)"
        log.append("\(configuration.appName) \(status)", level: code == 0 ? .info : .warning)
        finish(exitCode: code, error: nil)
    }

    private func scheduleEmptyFinish() {
        guard !finishing else { return }
        if appExited {
            finish(exitCode: 0, error: nil)
            return
        }
        emptyTimer?.invalidate()
        emptyTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.finishing, self.surfaceCount == 0 else { return }
                self.log.append("应用窗口已全部关闭，结束 Sclereid 会话", level: .info)
                self.finish(exitCode: 0, error: nil)
            }
        }
    }

    private func finish(exitCode: Int32, error: Error?) {
        guard !finishing else { return }
        finishing = true
        emptyTimer?.invalidate()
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
