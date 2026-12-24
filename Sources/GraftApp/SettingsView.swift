import SwiftUI
import AppKit
import GraftCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var environment: EnvironmentManager
    @State private var qemuDraft = ""
    @State private var pathError: String?
    @State private var isRefreshing = false

    var body: some View {
        Form {
            qemuSection
            resourcesSection
            runtimeSection
        }
        .formStyle(.grouped)
        .onAppear { qemuDraft = environment.qemuPath }
        .onChange(of: environment.qemuPath) { path in
            qemuDraft = path
            pathError = nil
        }
        .onChange(of: qemuDraft) { _ in pathError = nil }
        .onChange(of: environment.vmCPU) { _ in
            model.notifySettingChanged("来宾 vCPU")
            model.applySettingsToWrappers()
        }
        .onChange(of: environment.vmMemoryGB) { _ in
            model.notifySettingChanged("来宾内存")
            model.applySettingsToWrappers()
        }
    }

    private var qemuSection: some View {
        Section {
            LabeledContent("可执行文件") {
                HStack {
                    TextField("留空则自动检测", text: $qemuDraft)
                        .accessibilityLabel("QEMU 可执行文件路径")
                        .multilineTextAlignment(.leading)
                    Button("选取…", action: chooseQEMU)
                }
                .disabled(controlsDisabled)
            }
            if let pathError {
                Label(pathError, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            LabeledContent("当前使用") {
                if let path = environment.tools.qemu {
                    Text(path)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                } else {
                    Text("未找到 qemu-system-x86_64")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("恢复自动检测") { qemuDraft = "" }
                    .disabled(normalizedDraft.isEmpty)
                Spacer()
                Button("应用", action: applyQEMUPath)
                    .disabled(normalizedDraft == environment.qemuPath)
            }
            .disabled(controlsDisabled)
        } header: {
            Text("QEMU")
        } footer: {
            Text("输入或选取 qemu-system-x86_64 的路径后，点按「应用」。恢复自动检测也需应用才会生效。")
        }
    }

    private var resourcesSection: some View {
        Section {
            Stepper(value: $environment.vmCPU, in: 2...environment.maxVMCPU) {
                LabeledContent("虚拟 CPU", value: "\(environment.vmCPU) 核")
            }
            Stepper(value: $environment.vmMemoryGB, in: 2...environment.maxVMMemoryGB) {
                LabeledContent("内存", value: "\(environment.vmMemoryGB) GiB")
            }
        } header: {
            Text("来宾资源")
        } footer: {
            Text("每个来宾最多可分配 \(environment.maxVMCPU) 核和 \(environment.maxVMMemoryGB) GiB 内存。资源和 QEMU 路径的更改会更新已封装应用的启动配置，并在下次启动来宾时生效。")
        }
        .disabled(controlsDisabled)
    }

    private var runtimeSection: some View {
        Section("Sclereid 运行环境") {
            LabeledContent("状态", value: environment.state.displayName)
            if !environment.architecture.supportsSclereid {
                Label("当前宿主为 \(environment.architecture.displayName)，运行环境仅支持 Intel Mac。", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("打开运行环境目录") { model.openRuntimeDirectory() }
                Spacer()
                if isRefreshing {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("正在刷新运行环境")
                }
                Button("刷新") { refreshRuntime() }
                    .disabled(controlsDisabled)
                Button("准备运行环境") {
                    Task { await model.prepareRuntime() }
                }
                .disabled(controlsDisabled || !environment.architecture.supportsSclereid || environment.tools.qemu == nil)
            }
        }
    }

    private var controlsDisabled: Bool {
        model.isBusy || isRefreshing
    }

    private var normalizedDraft: String {
        let path = qemuDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path as NSString).expandingTildeInPath
    }

    private func chooseQEMU() {
        let panel = NSOpenPanel()
        panel.title = "选取 QEMU 可执行文件"
        panel.prompt = "选取"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let currentPath = normalizedDraft.isEmpty ? environment.tools.qemu : normalizedDraft
        if let currentPath, currentPath.hasPrefix("/") {
            panel.directoryURL = URL(fileURLWithPath: currentPath).deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url {
            qemuDraft = url.path
        }
    }

    private func applyQEMUPath() {
        let path = normalizedDraft
        guard !controlsDisabled, path != environment.qemuPath else { return }
        if !path.isEmpty {
            guard path.hasPrefix("/") else {
                pathError = "请输入绝对路径，或点按「选取…」选择文件。"
                return
            }
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let isRegularFile = (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            guard isRegularFile, FileManager.default.isExecutableFile(atPath: path) else {
                pathError = "路径未指向可执行文件。请确认文件存在且具有执行权限。"
                return
            }
        }
        pathError = nil
        environment.qemuPath = path
        model.notifySettingChanged("QEMU 路径")
        refreshRuntime(updateWrappers: true)
    }

    private func refreshRuntime(updateWrappers: Bool = false) {
        guard !controlsDisabled else { return }
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            await model.refresh()
            if updateWrappers {
                model.applySettingsToWrappers()
            }
        }
    }
}
