import SwiftUI
import AppKit
import GraftCore

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var environment: EnvironmentManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                GraftRuntimeStatus()
                Spacer()
                Button("刷新") { Task { await model.refresh() } }
                    .disabled(model.isBusy)
            }
            if environment.state == .notPrepared {
                Button("准备运行环境") { Task { await model.prepareRuntime() } }
                    .disabled(model.isBusy || !environment.architecture.supportsSclereid)
            } else if let error = environment.lastError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }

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
        .padding(GraftLayout.inset)
        .frame(width: 340)
        .task { if !model.isBusy { await environment.refresh() } }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("我的应用")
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
                        ForEach(model.wrappedApps) { app in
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
            .buttonStyle(.borderedProminent)
            Spacer()
            Button("退出 Graft") { NSApp.terminate(nil) }
        }
    }
}
