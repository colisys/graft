import SwiftUI
import AppKit
import GraftCore

enum GraftLayout {
    static let inset: CGFloat = 16
    static let corner: CGFloat = 12
    static let surface = Color(nsColor: .controlBackgroundColor).opacity(0.68)
}

struct GraftPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GraftLayout.corner, style: .continuous)
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(GraftLayout.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GraftLayout.surface, in: shape)
            .overlay { shape.stroke(.quaternary, lineWidth: 1) }
    }
}

struct GraftIconBadge: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct GraftRuntimeStatus: View {
    @EnvironmentObject private var environment: EnvironmentManager

    private var color: Color {
        switch environment.state {
        case .ready, .running: return .green
        case .notPrepared: return .orange
        case .failed: return .red
        case .unknown: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text("QEMU \(environment.state.displayName)").font(.callout.weight(.medium))
            }
            Text("\(environment.vmCPU) vCPU · \(environment.vmMemoryGB) GiB")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct GraftSectionTitle: View {
    let title: String
    var subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct GraftEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            GraftIconBadge(symbol: symbol, size: 44)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }
}

/// Real sidebar material (behind-window blur), matching the reference apps.
struct GraftSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
