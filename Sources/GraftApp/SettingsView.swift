import SwiftUI
import AppKit
import GraftCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var environment: EnvironmentManager

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                runtimePanel
                resourcesPanel
                imagesPanel
                hostPanel

                Text("Graft · GPL-3.0-or-later · 不重新分发任何第三方软件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            .padding(EdgeInsets(top: 0, leading: 22, bottom: 22, trailing: 22))
        }
        .onChange(of: environment.vmCPU) { _ in
            model.notifySettingChanged("来宾 vCPU")
            model.applySettingsToWrappers()
        }
        .onChange(of: environment.vmMemoryGB) { _ in
            model.notifySettingChanged("来宾内存")
            model.applySettingsToWrappers()
        }
    }

    private var runtimePanel: some View {
        GraftPanel(style: .solid) {
            GraftSectionTitle(
                "Sclereid 运行环境",
                subtitle: "来宾通过 QEMU 直接启动，使用 9p 共享的 Alpine 根文件系统与来宾桥传输画面和输入。"
            )
            HStack(spacing: 10) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 8, height: 8)
                Text("状态：\(environment.state.displayName)")
                    .font(.callout.weight(.medium))
                if let lastError = environment.lastError {
                    Text(lastError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                Spacer()
                Button("刷新") {
                    Task { await model.refresh() }
                }
                .controlSize(.small)
                .disabled(model.isBusy)
                Button("准备运行环境") {
                    Task { await model.prepareRuntime() }
                }
                .controlSize(.small)
                .disabled(model.isBusy || !environment.architecture.supportsSclereid)
            }
            .padding(.top, 10)

            if !environment.architecture.supportsSclereid {
                Label("Sclereid 当前仅支持 x86_64 Intel Mac 来宾；当前宿主为 \(environment.architecture.displayName)。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.top, 6)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("QEMU 可执行文件")
                    .font(.caption.weight(.medium))
                HStack {
                    TextField("留空自动查找 qemu-system-x86_64", text: $environment.qemuPath)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            model.notifySettingChanged("QEMU 路径")
                            model.applySettingsToWrappers()
                        }
                    Button("使用自动检测") {
                        environment.qemuPath = ""
                        model.notifySettingChanged("QEMU 路径")
                        model.applySettingsToWrappers()
                    }
                    .controlSize(.small)
                }
                Text(environment.tools.qemu.map { "当前使用：\($0)" } ?? "未找到 qemu-system-x86_64")
                    .font(.caption2.monospaced())
                    .foregroundStyle(environment.tools.qemu == nil ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("已封装的 .app 会保存自己的 session.json；修改资源或 QEMU 路径后，现有 .app 的启动配置会被自动更新。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
        }
    }

    private var resourcesPanel: some View {
        GraftPanel(style: .solid) {
            GraftSectionTitle(
                "来宾虚拟机资源",
                subtitle: "每个应用会话独占一个按需启动的 QEMU 来宾；修改后对新的会话，以及重新更新的 .app 生效。"
            )
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("vCPU")
                    Spacer()
                    Text("\(environment.vmCPU) 核")
                        .font(.callout.monospacedDigit())
                    Stepper("", value: $environment.vmCPU, in: 2...environment.maxVMCPU)
                        .labelsHidden()
                }
                HStack {
                    Text("内存")
                    Spacer()
                    Text("\(environment.vmMemoryGB) GiB")
                        .font(.callout.monospacedDigit())
                    Stepper("", value: $environment.vmMemoryGB, in: 2...environment.maxVMMemoryGB)
                        .labelsHidden()
                }
            }
            .padding(.top, 8)
            Text("宿主：\(environment.host.cpuCount) 核 · \(environment.host.formattedPhysicalMemory)。上限：\(environment.maxVMCPU) vCPU / \(environment.maxVMMemoryGB) GiB。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
    }

    private var imagesPanel: some View {
        GraftPanel(style: .solid) {
            GraftSectionTitle(
                "Alpine 镜像与来宾桥",
                subtitle: "运行环境由 Graft 自动下载并校验，保存在 Application Support/Graft/Sclereid。"
            )
            VStack(alignment: .leading, spacing: 6) {
                infoRow("Alpine 版本", "\(SclereidConstants.alpineVersion) (x86_64)")
                infoRow("来宾镜像", SclereidConstants.isoFileName)
                infoRow("基础用户空间", SclereidConstants.minirootfsFileName)
                infoRow("来宾桥", SclereidConstants.guestBridgePath)
                infoRow("共享协议", "9p rootfs · \(SclereidConstants.daxRegionBytes / (1 << 20)) MiB DAX 帧端口")
                infoRow("运行时目录", SclereidPaths.supportDirectory.path)
            }
            .padding(.top, 8)

            HStack {
                Button("打开运行环境目录") {
                    model.openRuntimeDirectory()
                }
                .controlSize(.small)
                Spacer()
            }
            .padding(.top, 8)
        }
    }

    private var hostPanel: some View {
        GraftPanel(style: .solid) {
            GraftSectionTitle("宿主信息")
            VStack(alignment: .leading, spacing: 6) {
                infoRow("CPU 架构", environment.architecture.displayName)
                infoRow("CPU 核心", "\(environment.host.cpuCount)")
                infoRow("物理内存", environment.host.formattedPhysicalMemory)
                infoRow("活动会话", "\(environment.activeSessionCount)")
                infoRow("已封装应用", "\(model.wrappedApps.count)")
                infoRow("来宾应用条目", "\(model.desktopEntries.count)")
            }
            .padding(.top, 8)
        }
    }

    private var stateColor: Color {
        switch environment.state {
        case .ready, .running: return .green
        case .notPrepared: return .orange
        case .failed: return .red
        case .unknown: return .secondary
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
