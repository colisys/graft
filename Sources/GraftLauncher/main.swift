//
// GraftLauncher — native launcher embedded in generated .app bundles.
// Copyright (C) 2026 The Graft Authors
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Generated wrappers use this small AppKit process as CFBundleExecutable.
// It reads Contents/Resources/session.json, boots the Sclereid guest through
// GraftCore, hosts the guest Wayland surfaces as native macOS windows, and
// tears everything down when the application exits.
//
import AppKit
import Foundation
import GraftCore

@MainActor
final class LauncherDelegate: NSObject, NSApplicationDelegate {
    private var runner: SclereidSessionRunner?
    private var logStore: LogStore?
    private var finished = false
    private var terminationReplyPending = false

    nonisolated override init() {
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        do {
            let configuration = try resolveConfiguration()
            let log = LogStore()
            self.logStore = log
            let runner = SclereidSessionRunner(configuration: configuration, log: log)
            self.runner = runner
            runner.onFinish = { [weak self] code, error in
                DispatchQueue.main.async {
                    self?.sessionDidFinish(code: code, error: error)
                }
            }
            runner.start()
            log.append("GraftLauncher 会话已启动：\(configuration.appName)", level: .info)
        } catch {
            presentFatal(error)
        }
    }

    private func resolveConfiguration() throws -> SclereidSessionConfiguration {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--config"), index + 1 < arguments.count {
            return try SclereidSessionConfiguration.load(from: URL(fileURLWithPath: arguments[index + 1]))
        }
        let bundleConfig = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("session.json")
        if FileManager.default.fileExists(atPath: bundleConfig.path) {
            return try SclereidSessionConfiguration.load(from: bundleConfig)
        }
        throw GraftError.sessionFailed("缺少 session.json；请从 Graft 重新生成该应用。")
    }

    private func sessionDidFinish(code: Int32, error: Error?) {
        finished = true
        if terminationReplyPending {
            terminationReplyPending = false
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        if let error {
            presentFatal(error)
            return
        }
        if code != 0 {
            logStore?.append("\(runner?.configuration.appName ?? "应用") 已退出（代码 \(code)）", level: .info)
        }
        NSApp.terminate(nil)
    }

    private func presentFatal(_ error: Error) {
        finished = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Graft 无法启动应用"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        if terminationReplyPending {
            terminationReplyPending = false
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        NSApp.terminate(nil)
    }

    private func installMainMenu() {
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
        NSApp.mainMenu = mainMenu
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !finished, let runner else { return .terminateNow }
        terminationReplyPending = true
        runner.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.terminationReplyPending else { return }
            self.terminationReplyPending = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

let application = NSApplication.shared
let delegate = LauncherDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.finishLaunching()
application.run()
