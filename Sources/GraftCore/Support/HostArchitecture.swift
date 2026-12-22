import Foundation
import Darwin

/// The CPU architecture of the macOS host.
public enum HostArchitecture: String, Sendable, CaseIterable {
    case arm64
    case x86_64

    public static var current: HostArchitecture {
        if let override = ProcessInfo.processInfo.environment["GRAFT_HOST_ARCH"],
           let architecture = HostArchitecture(rawValue: override) {
            return architecture
        }
        #if arch(arm64)
        return .arm64
        #else
        // Rosetta translates Graft, not the physical host that will run Linux.
        var translated: Int32 = 0
        var size = MemoryLayout.size(ofValue: translated)
        if sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0, translated == 1 {
            return .arm64
        }
        return .x86_64
        #endif
    }

    public var displayName: String {
        switch self {
        case .arm64: return "Apple Silicon (arm64)"
        case .x86_64: return "Intel (x86_64)"
        }
    }

    public var supportsSclereid: Bool { self == .x86_64 }
}

/// Hardware information used to size the Sclereid guest VM.
public struct HostResources: Sendable {
    public let architecture: HostArchitecture
    public let cpuCount: Int
    public let physicalMemoryBytes: UInt64

    public init(architecture: HostArchitecture, cpuCount: Int, physicalMemoryBytes: UInt64) {
        self.architecture = architecture
        self.cpuCount = cpuCount
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    public static var current: HostResources {
        HostResources(
            architecture: .current,
            cpuCount: max(1, ProcessInfo.processInfo.activeProcessorCount),
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    }

    public var recommendedVMCPU: Int {
        min(4, max(2, cpuCount - 1))
    }

    public var recommendedVMMemoryGB: Int {
        let gigabytes = Int(physicalMemoryBytes / 1_073_741_824)
        if gigabytes >= 16 { return 6 }
        return gigabytes >= 8 ? 4 : 2
    }

    public var formattedPhysicalMemory: String {
        ByteCountFormatter.string(fromByteCount: Int64(physicalMemoryBytes), countStyle: .memory)
    }
}
