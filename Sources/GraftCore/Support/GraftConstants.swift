import Foundation

/// Shared, immutable project-wide identifiers.
public enum GraftConstants {
    public static let appFolderName = "AquaLinux Apps"
    public static let appBundleIdentifierPrefix = "app.graft.linux."
    public static let menuBarBundleIdentifier = "app.graft.menubar"
    public static let runtimeName = "Sclereid"
}

/// Errors surfaced to the UI with a human readable Chinese description.
public enum GraftError: Error, LocalizedError, Sendable {
    case missingRuntime(String)
    case runtimeNotPrepared(String)
    case runtimeBusy(String)
    case commandFailed(String)
    case invalidDesktopEntry(String)
    case iconExtractionFailed(String)
    case wrapperGenerationFailed(String)
    case installFailed(String)
    case sessionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingRuntime(let message):
            return "Sclereid 运行环境不可用：\(message)"
        case .runtimeNotPrepared(let message):
            return "Sclereid 运行环境尚未准备：\(message)"
        case .runtimeBusy(let message):
            return "Sclereid 运行环境正忙：\(message)"
        case .commandFailed(let message):
            return message
        case .invalidDesktopEntry(let message):
            return "无法解析 .desktop 文件：\(message)"
        case .iconExtractionFailed(let message):
            return "无法提取应用图标：\(message)"
        case .wrapperGenerationFailed(let message):
            return "无法生成 macOS .app：\(message)"
        case .installFailed(let message):
            return "安装失败：\(message)"
        case .sessionFailed(let message):
            return "无法启动 Sclereid 应用会话：\(message)"
        }
    }
}
