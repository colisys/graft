import Foundation

/// Finds executables and application bundles without relying on the PATH of
/// the process that launched Graft (a Finder-launched `.app` has a very small
/// PATH, so Homebrew prefixes must be searched explicitly).
public enum BinaryLocator {
    public static let defaultSearchDirectories: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/local/bin",
        "/opt/local/sbin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin"
    ]

    /// Directories searched for command line tools, including the current PATH.
    public static var searchDirectories: [String] {
        var directories = defaultSearchDirectories
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    /// Locate an executable by name.
    public static func find(_ name: String, extraDirectories: [String] = []) -> String? {
        let fileManager = FileManager.default
        for directory in extraDirectories + searchDirectories {
            let candidate = (directory as NSString).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// The LaunchServices registrar, used to refresh icons of generated bundles.
    public static var launchServicesRegister: String {
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    }
}
