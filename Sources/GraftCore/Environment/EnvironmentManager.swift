import Foundation
import Combine

/// Observable runtime state and host settings for the Sclereid guest VM.
@MainActor
public final class EnvironmentManager: ObservableObject {
    public static let vmCPUDefaultsKey = "graft.vmCPU"
    public static let vmMemoryDefaultsKey = "graft.vmMemoryGB"
    public static let qemuPathDefaultsKey = "graft.qemuPath"

    public nonisolated let log: LogStore

    @Published public private(set) var state: SclereidRuntimeState = .unknown
    @Published public private(set) var tools = ToolLocations()
    @Published public private(set) var activeSessionCount = 0
    @Published public private(set) var lastRefresh = Date.distantPast
    @Published public private(set) var lastError: String?

    public let host = HostResources.current
    public let architecture = HostArchitecture.current

    /// Guest VM vCPU count. Applies to new sessions and generated wrappers.
    @Published public var vmCPU: Int {
        didSet {
            let clamped = min(max(2, vmCPU), maxVMCPU)
            if clamped != vmCPU {
                vmCPU = clamped
                return
            }
            UserDefaults.standard.set(vmCPU, forKey: Self.vmCPUDefaultsKey)
        }
    }

    /// Guest VM memory in GiB. Applies to new sessions and generated wrappers.
    @Published public var vmMemoryGB: Int {
        didSet {
            let clamped = min(max(2, vmMemoryGB), maxVMMemoryGB)
            if clamped != vmMemoryGB {
                vmMemoryGB = clamped
                return
            }
            UserDefaults.standard.set(vmMemoryGB, forKey: Self.vmMemoryDefaultsKey)
        }
    }

    /// Optional explicit QEMU executable path; empty uses auto-detection.
    @Published public var qemuPath: String {
        didSet {
            let trimmed = qemuPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { return }
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.qemuPathDefaultsKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.qemuPathDefaultsKey)
            }
            tools.qemu = SclereidProvisioner.resolveQEMU(preferred: trimmed.isEmpty ? nil : trimmed)
        }
    }

    public var resources: SclereidResources {
        SclereidResources(cpuCount: vmCPU, memoryGB: vmMemoryGB)
    }

    public var maxVMCPU: Int {
        max(2, min(8, max(1, host.cpuCount - 1)))
    }

    public var maxVMMemoryGB: Int {
        let gigabytes = Int(host.physicalMemoryBytes / 1_073_741_824)
        return max(2, min(16, gigabytes - 2))
    }

    public init(log: LogStore = LogStore()) {
        self.log = log
        let storedCPU = UserDefaults.standard.integer(forKey: Self.vmCPUDefaultsKey)
        let cpuSeed = storedCPU > 0 ? storedCPU : HostResources.current.recommendedVMCPU
        let maxCPU = max(2, min(8, max(1, HostResources.current.cpuCount - 1)))
        self.vmCPU = min(max(2, cpuSeed), maxCPU)

        let storedMemory = UserDefaults.standard.integer(forKey: Self.vmMemoryDefaultsKey)
        let memorySeed = storedMemory > 0 ? storedMemory : HostResources.current.recommendedVMMemoryGB
        let gigabytes = Int(HostResources.current.physicalMemoryBytes / 1_073_741_824)
        let maxMemory = max(2, min(16, gigabytes - 2))
        self.vmMemoryGB = min(max(2, memorySeed), maxMemory)

        let storedQEMU = UserDefaults.standard.string(forKey: Self.qemuPathDefaultsKey) ?? ""
        self.qemuPath = storedQEMU
        self.tools = Self.locateTools(preferredQEMU: storedQEMU.isEmpty ? nil : storedQEMU)
        SessionRegistry.prepare()
        self.activeSessionCount = SessionRegistry.activeCount()
    }

    public static func locateTools(preferredQEMU: String? = nil) -> ToolLocations {
        var locations = ToolLocations()
        locations.qemu = SclereidProvisioner.resolveQEMU(preferred: preferredQEMU)
        locations.bsdtar = BinaryLocator.find("bsdtar")
        locations.tar = FileManager.default.isExecutableFile(atPath: "/usr/bin/tar")
            ? "/usr/bin/tar"
            : BinaryLocator.find("tar")
        locations.curl = BinaryLocator.find("curl") ?? "/usr/bin/curl"
        locations.iconutil = FileManager.default.isExecutableFile(atPath: "/usr/bin/iconutil")
            ? "/usr/bin/iconutil"
            : BinaryLocator.find("iconutil")
        locations.lsregister = FileManager.default.isExecutableFile(atPath: BinaryLocator.launchServicesRegister)
            ? BinaryLocator.launchServicesRegister
            : nil
        return locations
    }

    public var dependencySummary: String {
        if !architecture.supportsSclereid {
            return "Sclereid 当前仅支持 x86_64 Intel Mac 来宾"
        }
        if tools.qemu == nil {
            return "未找到 qemu-system-x86_64"
        }
        return tools.qemu ?? ""
    }

    public func refresh() async {
        let stale = SessionRegistry.takeStaleSessions()
        if !stale.isEmpty {
            log.append("清理 \(stale.count) 个已结束的 Sclereid 会话标记", level: .info)
        }
        tools = Self.locateTools(preferredQEMU: qemuPath.isEmpty ? nil : qemuPath)
        activeSessionCount = SessionRegistry.activeCount()

        if !architecture.supportsSclereid || tools.qemu == nil {
            state = .failed
            lastError = dependencySummary
        } else if activeSessionCount > 0 {
            state = .running
            lastError = nil
        } else if SclereidProvisioner.isPrepared() {
            state = .ready
            lastError = nil
        } else {
            state = .notPrepared
            lastError = nil
        }
        lastRefresh = Date()
    }

    public func noteActivity() {
        // Sclereid sessions own and stop their own VM; no host idle daemon is needed.
    }
}
