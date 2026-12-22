import Foundation

/// State of the Sclereid Linux guest runtime as observed by the app.
public enum SclereidRuntimeState: String, Sendable {
    case unknown
    case notPrepared
    case ready
    case running
    case failed

    public var displayName: String {
        switch self {
        case .unknown: return "检测中"
        case .notPrepared: return "未准备"
        case .ready: return "已就绪"
        case .running: return "运行中"
        case .failed: return "不可用"
        }
    }

    public var isRunning: Bool { self == .running }
}

/// Resolved paths of host tools used by the Sclereid runtime.
public struct ToolLocations: Sendable, Equatable {
    public var qemu: String?
    public var bsdtar: String?
    public var tar: String?
    public var curl: String?
    public var iconutil: String?
    public var lsregister: String?

    public init() {}

    public var qemuAvailable: Bool { qemu != nil }
}
