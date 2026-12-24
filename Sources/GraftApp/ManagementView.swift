import SwiftUI
import AppKit
import GraftCore

final class ManagementWindowDelegate: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}

enum ManagementTab: String, Identifiable {
    case store
    case guestApps
    case wrapped
    case custom
    case logs
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .store: return "应用商店"
        case .guestApps: return "Linux 应用"
        case .wrapped: return "我的应用"
        case .custom: return "自定义安装"
        case .logs: return "日志"
        case .settings: return "QEMU 设置"
        }
    }

    var subtitle: String {
        switch self {
        case .store: return "安装 Alpine 软件，自动生成可在访达中打开的应用。"
        case .guestApps: return "为虚拟机中已安装的软件创建 macOS 快捷方式。"
        case .wrapped: return "启动 Linux 应用，或在访达中管理它们的 macOS 快捷方式。"
        case .custom: return "安装 Alpine 软件包或本地 APK，或在来宾中运行自定义构建命令。"
        case .logs: return "查看运行时日志、下载与构建输出。"
        case .settings: return "配置虚拟机和 Alpine 运行环境。"
        }
    }

    var symbol: String {
        switch self {
        case .store: return "square.grid.2x2"
        case .guestApps: return "shippingbox"
        case .wrapped: return "macwindow"
        case .custom: return "terminal"
        case .logs: return "doc.text"
        case .settings: return "gearshape"
        }
    }
}

struct ManagementView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var environment: EnvironmentManager
    @AppStorage("graft.managementTab") private var tab: ManagementTab = .wrapped
    @State private var pendingInstall: PresetApp?
    @State private var pendingRemove: WrappedApp?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 190)
            Divider().ignoresSafeArea()

            VStack(spacing: 0) {
                pageHeader

                if tab != .settings, let banner = runtimeBanner {
                    banner
                        .padding(.horizontal, 22)
                        .padding(.bottom, 10)
                }

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                statusBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 860, minHeight: 560)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.isBusy { Task { await environment.refresh() } }
        }
        .onChange(of: model.showingError) { shown in
            if !shown { model.dismissError() }
        }
        .alert("出错了", isPresented: $model.showingError) {
            if model.shouldOfferRuntimeRecovery {
                Button("准备运行环境") {
                    Task { await model.prepareRuntime() }
                }
                .disabled(model.isBusy)
            }
            Button("好", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "未知错误")
        }
        .alert("安装 \(pendingInstall?.name ?? "")？", isPresented: Binding(
            get: { pendingInstall != nil },
            set: { if !$0 { pendingInstall = nil } }
        )) {
            Button("安装") {
                guard let preset = pendingInstall else { return }
                pendingInstall = nil
                Task { await model.installPreset(preset) }
            }
            Button("取消", role: .cancel) { pendingInstall = nil }
        } message: {
            if let preset = pendingInstall {
                Text(InstallNotice.message(
                    software: preset.name,
                    detail: "\(preset.summary)\n将安装 Alpine 软件包：\(preset.packages.joined(separator: " "))。需要先准备 QEMU 运行环境。"
                ))
            }
        }
        .alert("移除快捷方式？", isPresented: Binding(
            get: { pendingRemove != nil },
            set: { if !$0 { pendingRemove = nil } }
        )) {
            Button("移到废纸篓", role: .destructive) {
                guard let app = pendingRemove else { return }
                pendingRemove = nil
                Task { await model.removeWrappedApp(app) }
            }
            Button("取消", role: .cancel) { pendingRemove = nil }
        } message: {
            Text("仅移除生成的 macOS .app 快捷方式与安装记录；不会卸载来宾中的软件，也不会删除你的用户数据。")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 40, height: 40)
                Text("Graft").font(.title2.weight(.semibold))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
            navButton(.wrapped)
            navButton(.guestApps)
            Divider().padding(12)
            navButton(.store)
            navButton(.custom)
            Spacer(minLength: 16)
            navButton(.logs)
            navButton(.settings)
            Divider().padding(.vertical, 8)
            GraftRuntimeStatus().padding(.horizontal, 8)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(GraftSidebarMaterial())
    }

    private func navButton(_ item: ManagementTab) -> some View {
        Button {
            tab = item
        } label: {
            Label(item.title, systemImage: item.symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .foregroundStyle(Color.primary)
                .background(
                    tab == item ? Color.accentColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == item ? .isSelected : [])
    }

    // MARK: - Header and content

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tab.title)
                .font(.title2.bold())
            Text(tab.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(EdgeInsets(top: 20, leading: 22, bottom: 12, trailing: 22))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var runtimeBanner: AnyView? {
        switch environment.state {
        case .ready, .running:
            return nil
        case .unknown:
            return nil
        case .notPrepared:
            return AnyView(HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("QEMU 运行环境尚未准备")
                        .font(.callout.weight(.semibold))
                    Text("首次使用需要下载 Alpine 镜像并初始化来宾用户空间。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("准备运行环境") {
                    Task { await model.prepareRuntime() }
                }
                .controlSize(.small)
                .disabled(model.isBusy || !environment.architecture.supportsSclereid)
            }
            .padding(12)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.orange.opacity(0.25), lineWidth: 1)
            })
        case .failed:
            return AnyView(HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("QEMU 运行环境不可用")
                        .font(.callout.weight(.semibold))
                    Text(environment.lastError ?? environment.dependencySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("查看设置") {
                    tab = .settings
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.red.opacity(0.2), lineWidth: 1)
            })
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .store:
            StoreTabView(pendingInstall: $pendingInstall)
        case .guestApps:
            GuestAppsTabView()
        case .wrapped:
            WrappedAppsTabView(pendingRemove: $pendingRemove) { tab = .store }
        case .custom:
            CustomInstallTabView()
        case .logs:
            LogsView()
        case .settings:
            SettingsView()
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            if let busyMessage = model.busyMessage {
                ProgressView().controlSize(.small)
                Text(busyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !model.isBusy, let toast = model.toast {
                Label(toast, systemImage: "info.circle").font(.callout).lineLimit(1)
            }
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r")
            .disabled(model.isBusy)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Store

private struct StoreTabView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var pendingInstall: PresetApp?

    var body: some View {
        List(model.presets) { preset in
            HStack(spacing: 16) {
                GraftIconBadge(symbol: preset.symbolName, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name).font(.headline)
                    Text(preset.summary).foregroundStyle(.secondary)
                    Text(preset.packages.joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if let app = model.wrappedApp(for: preset) {
                    Button("启动") { model.launch(app) }
                } else {
                    Button("安装…") { pendingInstall = preset }
                }
            }
            .buttonStyle(.bordered)
            .disabled(model.isBusy)
            .padding(.vertical, 8)
        }
        .listStyle(.inset)
    }
}

// MARK: - Guest apps

private struct GuestAppsTabView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.desktopEntries.isEmpty {
                    GraftPanel() {
                        GraftEmptyState(
                            symbol: "shippingbox",
                            title: "尚未发现来宾应用",
                            message: model.environment.state.isRunning || model.environment.state == .ready
                                ? "来宾中没有可用的 .desktop 条目。可在应用商店或自定义安装中安装软件包。"
                                : "请先准备 QEMU 运行环境并安装软件包。",
                            actionTitle: "刷新",
                            action: { Task { await model.refresh() } }
                        )
                    }
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(model.desktopEntries) { entry in
                            entryRow(entry)
                        }
                    }
                }
            }
            .padding(EdgeInsets(top: 0, leading: 22, bottom: 22, trailing: 22))
        }
    }

    private func entryRow(_ entry: DesktopEntry) -> some View {
        let wrapped = model.wrappedApp(for: entry)
        return GraftPanel() {
            HStack(spacing: 12) {
                GraftIconBadge(symbol: "app.dashed", size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.callout.weight(.medium))
                    if let comment = entry.comment, !comment.isEmpty {
                        Text(comment)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Text(entry.filePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let wrapped {
                    Label("已封装", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Button("启动") {
                        model.launch(wrapped)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.isBusy)
                } else {
                    Button("封装为 .app") {
                        Task { await model.wrapDesktopEntry(entry) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }
            }
        }
    }
}

// MARK: - Wrapped apps

private struct WrappedAppsTabView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var pendingRemove: WrappedApp?
    let openStore: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.wrappedApps.isEmpty {
                    GraftPanel() {
                        GraftEmptyState(
                            symbol: "macwindow",
                            title: "还没有应用",
                            message: "从应用商店安装软件，或在「Linux 应用」中创建快捷方式。",
                            actionTitle: "浏览应用商店", action: openStore
                        )
                    }
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(model.wrappedApps) { app in
                            wrappedRow(app)
                        }
                    }
                }
            }
            .padding(EdgeInsets(top: 0, leading: 22, bottom: 22, trailing: 22))
        }
    }

    private func wrappedRow(_ app: WrappedApp) -> some View {
        GraftPanel() {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path))
                    .resizable()
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.callout.weight(.medium))
                    Text(app.bundleURL.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("启动") {
                    model.launch(app)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isBusy)
                Button("在访达中显示") {
                    model.revealInFinder(app)
                }
                .controlSize(.small)
                Button(role: .destructive) {
                    pendingRemove = app
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(model.isBusy)
                .help("移除快捷方式")
            }
        }
    }
}

// MARK: - Custom install

private struct CustomInstallTabView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                packagePanel
                localPackagePanel
                sourcePanel

                Text(InstallNotice.shortDisclaimer)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 4)
            }
            .padding(EdgeInsets(top: 0, leading: 22, bottom: 22, trailing: 22))
        }
    }

    private var packagePanel: some View {
        GraftPanel() {
            GraftSectionTitle(
                "Alpine 软件包",
                subtitle: "输入一个或多个 Alpine 软件包名（空格分隔），通过 apk 安装到来宾根文件系统。"
            )
            HStack(spacing: 8) {
                TextField("例如：firefox vlc gimp", text: $model.customPackage)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        Task { await model.installCustomPackage() }
                    }
                Button("安装软件包") {
                    Task { await model.installCustomPackage() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.customPackage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 8)
        }
    }

    private var localPackagePanel: some View {
        GraftPanel() {
            GraftSectionTitle(
                "本地 APK",
                subtitle: "选择下载到本机的 .apk 文件，Graft 会将其复制到来宾并交给 apk 安装。"
            )
            HStack {
                Button("选择 APK 文件…") {
                    Task { await model.installLocalPackage() }
                }
                .disabled(model.isBusy)
                Spacer()
            }
            .padding(.top, 8)
        }
    }

    private var sourcePanel: some View {
        GraftPanel() {
            GraftSectionTitle(
                "源码 / 自定义命令",
                subtitle: "在来宾根文件系统的 shell 中运行构建命令；输出会写入调试日志。"
            )
            TextEditor(text: $model.sourceCommand)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 170)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(.primary.opacity(0.08), lineWidth: 1)
                }
                .padding(.top, 8)
            HStack {
                Toggle("同时安装 build-base 构建依赖", isOn: $model.installBuildTools)
                    .toggleStyle(.checkbox)
                Spacer()
                Button("运行") {
                    Task { await model.runSourceInstall() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.sourceCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 8)
        }
    }
}
