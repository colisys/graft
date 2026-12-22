import SwiftUI
import AppKit
import GraftCore

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var environment: EnvironmentManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            statusBlock

            if let busyMessage = model.busyMessage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busyMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if let toast = model.toast {
                Label(toast, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().opacity(0.6)
            appsSection
            Divider().opacity(0.6)
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Graft")
                    .font(.headline)
                Text("Sclereid")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if environment.activeSessionCount > 0 {
                Text("\(environment.activeSessionCount) 个运行中")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .help("退出 Graft")
        }
    }

    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text("Sclereid \(environment.state.displayName)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(environment.vmCPU) vCPU · \(environment.vmMemoryGB) GiB")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                if environment.state == .notPrepared || environment.state == .failed {
                    Button("准备运行环境") {
                        Task { await model.prepareRuntime() }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy || !environment.architecture.supportsSclereid)
                }

                Button("刷新") {
                    Task { await model.refresh() }
                }
                .controlSize(.small)
                .disabled(model.isBusy)

                Button("管理窗口") {
                    model.showManagementWindow()
                }
                .controlSize(.small)

                Spacer()
            }
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var statusColor: Color {
        switch environment.state {
        case .ready, .running: return .green
        case .notPrepared: return .orange
        case .failed: return .red
        case .unknown: return .secondary
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("已封装应用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.wrappedApps.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if model.wrappedApps.isEmpty {
                Text("还没有应用。打开「管理窗口」安装 Linux 软件并生成 .app。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.wrappedApps.prefix(10)) { app in
                            appRow(app)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
    }

    private func appRow(_ app: WrappedApp) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path))
                .resizable()
                .frame(width: 18, height: 18)
            Text(app.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                model.launch(app)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .disabled(model.isBusy)
            .help("启动 \(app.name)")
        }
        .contentShape(Rectangle())
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("打开管理窗口") {
                model.showManagementWindow()
            }
            .buttonStyle(.plain)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            Spacer()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption2)
        }
    }
}
