import Foundation
import Darwin

/// Line/buffer oriented wrapper around QEMU's serial stdio. All blocking
/// waiting happens on a background thread; callers run VM boot on a detached
/// task so the AppKit main thread stays responsive.
final class SclereidSerialConsole: @unchecked Sendable {
    let prompt: String
    var onNewData: ((String) -> Void)?

    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let condition = NSCondition()
    private var buffer = ""
    private var reachedEOF = false
    private let writeLock = NSLock()
    private let debugLog: FileHandle?

    init(process: Process, inputPipe: Pipe, outputPipe: Pipe, prompt: String) {
        self.process = process
        self.input = inputPipe.fileHandleForWriting
        self.output = outputPipe.fileHandleForReading
        self.prompt = prompt
        if let path = ProcessInfo.processInfo.environment["GRAFT_SERIAL_LOG"], !path.isEmpty {
            FileManager.default.createFile(atPath: path, contents: nil)
            self.debugLog = try? FileHandle(forWritingTo: URL(fileURLWithPath: path))
        } else {
            self.debugLog = nil
        }
        Thread.detachNewThread { [weak self] in
            self?.readLoop()
        }
    }

    private func readLoop() {
        let fd = output.fileDescriptor
        let capacity = 8192
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { bytes.deallocate() }
        while true {
            let count = Darwin.read(fd, bytes, capacity)
            if count > 0 {
                let data = Data(bytes: bytes, count: count)
                try? debugLog?.write(contentsOf: data)
                let text = String(decoding: data, as: UTF8.self)
                condition.lock()
                buffer.append(text)
                if buffer.count > 4_000_000 {
                    buffer.removeFirst(buffer.count - 2_000_000)
                }
                condition.broadcast()
                condition.unlock()
                onNewData?(text)
                continue
            }
            if count < 0 && errno == EINTR {
                continue
            }
            condition.lock()
            reachedEOF = true
            condition.broadcast()
            condition.unlock()
            return
        }
    }

    func write(_ text: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try input.write(contentsOf: Data(text.utf8))
    }

    /// Waits for `needle`, consuming the buffer up to and including it.
    @discardableResult
    func waitFor(_ needle: String, timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let range = buffer.range(of: needle) {
                let consumed = String(buffer[..<range.upperBound])
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return consumed
            }
            if reachedEOF {
                throw GraftError.sessionFailed("串口在等待「\(needle)」时关闭。\n\(String(buffer.suffix(1200)))")
            }
            if Date() >= deadline {
                if let range = buffer.range(of: needle) {
                    let consumed = String(buffer[..<range.upperBound])
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return consumed
                }
                throw GraftError.sessionFailed("等待「\(needle)」超时（\(Int(timeout)) 秒）。\n\(String(buffer.suffix(1200)))")
            }
            _ = condition.wait(until: deadline)
        }
    }

    func bufferTail(_ count: Int = 1200) -> String {
        condition.lock()
        defer { condition.unlock() }
        return String(buffer.suffix(count))
    }

    /// Runs a command in the live Alpine shell and returns its exit code and
    /// output before the next prompt.
    @discardableResult
    func run(_ command: String, timeout: TimeInterval) throws -> (exitCode: Int32, output: String) {
        let token = "__GRAFT_RC_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))"
        let line = "{ \(command)\n}; graft_rc=$?; printf '\\n\(token)=%s:END\\n' \"$graft_rc\"\n"
        try write(line)
        let output = try waitFor("\(token)=", timeout: timeout)
        let rcText = try waitFor(":END", timeout: 10)
        let digits = String(rcText.prefix { $0.isNumber })
        let exitCode = Int32(digits) ?? -1
        _ = try waitFor(prompt, timeout: 30)
        return (exitCode, output)
    }

    func closeInput() {
        try? input.close()
    }
}

/// Owns one QEMU process, its Alpine live ISO boot and 9p-shared rootfs,
/// and the serial console used to drive guest setup and application launch.
public final class SclereidVM: @unchecked Sendable {
    public let resources: SclereidResources
    public let networkEnabled: Bool
    public let outputScale: Int
    public let qemuPath: String
    public let log: LogStore?
    public let generation: UInt32
    public let workDirectory: URL
    public let regionURL: URL
    public let framePortURL: URL
    public let framePortPath: String
    public let sessionID: String

    private var process: Process?
    private var console: SclereidSerialConsole?
    private var lockFD: Int32 = -1
    private var booted = false
    private var stopped = false
    private let stateLock = NSLock()
    private let bridgeLogGuestPath: String
    private let appLogGuestPath: String
    private var appExitToken: String?
    public var onAppExit: ((Int32) -> Void)?

    /// Serial prompt printed by Alpine's live ISO after root login.
    private static let shellPrompt = "localhost:~# "

    public init(
        resources: SclereidResources,
        qemuPath: String,
        networkEnabled: Bool = true,
        outputScale: Int = 1,
        log: LogStore? = nil,
        generation: UInt32? = nil
    ) throws {
        if let generation, !(1...65535).contains(generation) {
            throw SclereidProtocolError.incompatibleHello("generation")
        }
        try SclereidPaths.prepareDirectories()
        self.resources = resources
        self.qemuPath = qemuPath
        self.networkEnabled = networkEnabled
        self.outputScale = max(1, min(2, outputScale))
        self.log = log
        self.generation = generation ?? UInt32.random(in: 1...65535)
        self.workDirectory = try SclereidPaths.makeSessionDirectory()
        self.regionURL = workDirectory.appendingPathComponent("region", isDirectory: false)
        self.framePortURL = workDirectory.appendingPathComponent("frames", isDirectory: false)
        self.framePortPath = framePortURL.path
        self.sessionID = workDirectory.lastPathComponent
        self.bridgeLogGuestPath = "\(SclereidConstants.guestMountRoot)/var/log/graft-bridge-\(sessionID).log"
        self.appLogGuestPath = "\(SclereidConstants.guestMountRoot)/var/log/graft-app-\(sessionID).log"
    }

    deinit {
        cleanupLocked()
    }

    public var bridgeLogHostURL: URL {
        SclereidPaths.rootfsDirectory.appendingPathComponent("var/log/graft-bridge-\(sessionID).log")
    }

    public var appLogHostURL: URL {
        SclereidPaths.rootfsDirectory.appendingPathComponent("var/log/graft-app-\(sessionID).log")
    }

    private func acquireRuntimeLock() throws {
        let fd = open(SclereidPaths.runtimeLockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw GraftError.runtimeNotPrepared("无法创建运行时锁：\(String(cString: strerror(errno)))")
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw GraftError.runtimeBusy("另一个 Sclereid 会话正在使用来宾运行环境，请稍后重试")
        }
        lockFD = fd
    }

    private func releaseRuntimeLock() {
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
    }

    private func cleanupLocked() {
        if let process {
            if process.isRunning {
                process.terminate()
            }
            process.terminationHandler = nil
        }
        console?.onNewData = nil
        console?.closeInput()
        process = nil
        console = nil
        releaseRuntimeLock()
        if FileManager.default.fileExists(atPath: workDirectory.path) {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    /// Boots QEMU, logs into Alpine, mounts the DAX region and 9p rootfs.
    /// This is a blocking method; call it from a background task.
    public func start(progress: (@Sendable (String) -> Void)? = nil) throws {
        guard !booted else { return }
        guard SclereidProvisioner.hostBootFilesReady() else {
            throw GraftError.runtimeNotPrepared("缺少 Alpine 来宾镜像或 Sclereid 来宾桥，请先在 Graft 中准备运行环境")
        }
        try acquireRuntimeLock()
        defer {
            if !booted {
                cleanupLocked()
            }
        }

        let fileManager = FileManager.default
        guard fileManager.createFile(atPath: regionURL.path, contents: nil) else {
            throw GraftError.sessionFailed("无法创建 DAX 共享内存文件")
        }
        let regionHandle = try FileHandle(forWritingTo: regionURL)
        try regionHandle.truncate(atOffset: UInt64(SclereidConstants.daxRegionBytes))
        try regionHandle.close()

        progress?("启动 Sclereid 来宾虚拟机…")
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: qemuPath)
        var arguments = [
            "-machine", "q35,accel=hvf",
            "-cpu", "host",
            "-m", "\(resources.memoryMegabytes)M,slots=1,maxmem=\(resources.maxMemoryMegabytes)M",
            "-smp", "\(resources.cpuCount)",
            "-display", "none",
            "-monitor", "none",
            "-serial", "stdio",
            "-no-reboot",
            "-nic", networkEnabled ? "user,model=virtio-net-pci" : "none",
            "-kernel", SclereidPaths.kernelURL.path,
            "-initrd", SclereidPaths.initramfsURL.path,
            "-cdrom", SclereidPaths.isoURL.path,
            "-append", "console=ttyS0,115200 modules=loop,squashfs,sd-mod,sr-mod",
            "-object", "memory-backend-file,id=r,size=\(SclereidConstants.daxRegionBytes),mem-path=\(regionURL.path),share=on",
            "-device", "virtio-pmem-pci,memdev=r",
            "-device", "virtio-serial-pci,id=v",
            "-fsdev", "local,id=graftfs,path=\(SclereidPaths.rootfsDirectory.path),security_model=none",
            "-device", "virtio-9p-pci,fsdev=graftfs,mount_tag=graft",
            "-chardev", "socket,id=f0,path=\(framePortPath),server=on,wait=off",
            "-device", "virtserialport,bus=v.0,nr=1,chardev=f0,name=frames"
        ]
        if !process.isRunning {
            // keep the array mutable for debugging/overrides below
            arguments.append("-name")
            arguments.append("graft-\(sessionID)")
        }
        process.arguments = arguments
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        let console = SclereidSerialConsole(
            process: process,
            inputPipe: inputPipe,
            outputPipe: outputPipe,
            prompt: Self.shellPrompt
        )
        console.onNewData = { [weak self] chunk in
            self?.inspectSerialChunk(chunk)
        }
        self.process = process
        self.console = console

        do {
            try process.run()
        } catch {
            throw GraftError.sessionFailed("无法启动 QEMU（\(qemuPath)）：\(error.localizedDescription)")
        }

        _ = try console.waitFor("localhost login:", timeout: 90)
        try console.write("root\n")
        _ = try console.waitFor(Self.shellPrompt, timeout: 20)
        try console.write("stty -echo\n")
        _ = try console.waitFor(Self.shellPrompt, timeout: 10)

        progress?("初始化来宾挂载与帧传输…")
        let modules = [
            "modprobe virtio_pmem",
            "modprobe nd_pmem",
            "modprobe ext4",
            "modprobe virtio_console",
            "modprobe 9p",
            "modprobe 9pnet",
            "modprobe 9pnet_virtio",
            "modprobe virtio_net",
            "modprobe virtio_blk"
        ].joined(separator: "; ")
        let setup = """
        \(modules); mdev -s; apk add --no-network e2fsprogs
        """
        let setupResult = try console.run(setup, timeout: 120)
        guard setupResult.exitCode == 0 else {
            throw GraftError.sessionFailed("来宾基础模块或 e2fsprogs 准备失败（rc=\(setupResult.exitCode)）。\n\(setupResult.output.suffix(1200))")
        }

        let mounts = """
        (
        set -e
        mkfs.ext4 -F -q -b 4096 /dev/pmem0
        mount -t ext4 -o dax=always /dev/pmem0 /mnt
        mkdir -p /graft
        mount -t 9p -o trans=virtio,version=9p2000.L,msize=1048576,access=any,cache=loose,noatime graft /graft
        mount -t proc proc /graft/proc
        mount -t sysfs sysfs /graft/sys
        mount --bind /dev /graft/dev
        mount --bind /mnt /graft/mnt
        mount -t tmpfs -o mode=1777 tmpfs /graft/tmp
        mkdir -p /graft/tmp/m2
        chmod 700 /graft/tmp/m2
        )
        """
        let mountResult = try console.run(mounts, timeout: 60)
        guard mountResult.exitCode == 0 else {
            throw GraftError.sessionFailed("来宾挂载失败（rc=\(mountResult.exitCode)）。\n\(mountResult.output.suffix(1200))")
        }

        if networkEnabled {
            // DHCP is best-effort for app sessions: installs surface their own
            // network failures, and a GUI app can still run offline.
            let net = """
            ip link set eth0 up 2>/dev/null; udhcpc -i eth0 -q -n -t 2 >/dev/null 2>&1 || true; echo nameserver 10.0.2.3 > /graft/etc/resolv.conf
            """
            _ = try console.run(net, timeout: 25)
        }

        if !fileManager.isExecutableFile(atPath: SclereidPaths.guestBridgeURL.path) {
            throw GraftError.runtimeNotPrepared("来宾根文件系统缺少 Sclereid 桥，请重新准备运行环境")
        }
        booted = true
    }

    private func inspectSerialChunk(_ chunk: String) {
        stateLock.lock()
        let token = appExitToken
        stateLock.unlock()
        guard let token, let range = chunk.range(of: "\(token)=") else { return }
        let rest = chunk[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty else { return }
        stateLock.lock()
        if appExitToken == token {
            appExitToken = nil
            stateLock.unlock()
            onAppExit?(Int32(digits) ?? 0)
        } else {
            stateLock.unlock()
        }
    }

    /// Runs a command in the live guest shell (not chrooted).
    @discardableResult
    public func runGuestShell(_ command: String, timeout: TimeInterval) throws -> (exitCode: Int32, output: String) {
        guard booted, let console else {
            throw GraftError.sessionFailed("来宾虚拟机尚未启动")
        }
        return try console.run(command, timeout: timeout)
    }

    /// Starts the accepted M2 Wayland bridge inside the chrooted rootfs.
    public func startBridge(generation: UInt32? = nil, outputScale: Int? = nil, privateClipboard: Bool = false) throws {
        guard booted, let console else {
            throw GraftError.sessionFailed("来宾虚拟机尚未启动")
        }
        let gen = generation ?? self.generation
        guard (1...65535).contains(gen) else { throw SclereidProtocolError.incompatibleHello("generation") }
        let scale = max(1, min(2, outputScale ?? self.outputScale))
        let bridgeScript = """
        set -- /dev/vport*p1
        if [ ! -c "$1" ]; then echo "virtio serial port missing" >&2; exit 1; fi
        exec 3<>"$1"
        export XDG_RUNTIME_DIR=\(SclereidConstants.guestRuntimeDirectory) WAYLAND_DISPLAY=\(SclereidConstants.guestWaylandDisplay)
        export XKB_CONFIG_ROOT=/usr/share/X11/xkb
        export M2_SHARED=1 M2_GTK_KEYBOARD=1 M2_GTK_SSD=1 M2_ROOT_GEOMETRY=1 M2_REPORT_CAPACITY=1
        \(privateClipboard ? "export M2_PRIVATE_CLIPBOARD=1" : "unset M2_PRIVATE_CLIPBOARD")
        export M2_OUTPUT_SCALE=\(scale) M2_SESSION=\(gen)
        exec \(SclereidConstants.guestBridgePath) shared-popup <&3 >&3
        """
        let command = "( chroot \(SclereidConstants.guestMountRoot) /bin/sh -c \(ShellQuote.quote(bridgeScript)) < /dev/null > \(bridgeLogGuestPath) 2>&1; echo \"__GRAFT_BRIDGE_EXIT=$?\" > /dev/ttyS0 ) &"
        let result = try console.run(command, timeout: 15)
        guard result.exitCode == 0 else {
            throw GraftError.sessionFailed("无法启动来宾桥（rc=\(result.exitCode)）。\n\(result.output.suffix(800))")
        }
    }

    /// Launches a desktop entry inside the chrooted rootfs. Output is saved to
    /// a log under the guest rootfs; the exit status is reported through
    /// `onAppExit` via a serial marker.
    public func launchApp(tokens: [String], environment: [String: String]? = nil) throws {
        guard booted, let console else {
            throw GraftError.sessionFailed("来宾虚拟机尚未启动")
        }
        let token = "__GRAFT_APP_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))"
        stateLock.lock()
        appExitToken = token
        stateLock.unlock()

        var env: [String: String] = [
            "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "HOME": "/home/graft",
            "USER": "graft",
            "LOGNAME": "graft",
            "SHELL": "/bin/sh",
            "TERM": "xterm-256color",
            "LANG": "C.UTF-8",
            "XDG_RUNTIME_DIR": SclereidConstants.guestRuntimeDirectory,
            "WAYLAND_DISPLAY": SclereidConstants.guestWaylandDisplay,
            "XDG_CURRENT_DESKTOP": "Graft",
            "XDG_SESSION_TYPE": "wayland",
            "GDK_BACKEND": "wayland",
            "QT_QPA_PLATFORM": "wayland",
            "SDL_VIDEODRIVER": "wayland",
            "MOZ_ENABLE_WAYLAND": "1",
            "ELECTRON_OZONE_PLATFORM_HINT": "wayland"
        ]
        environment?.forEach { env[$0.key] = $0.value }
        // Never pass an X11 display into the guest: there is no X server.
        env.removeValue(forKey: "DISPLAY")

        let envAssignments = env
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(ShellQuote.quote($0.value))" }
            .joined(separator: " ")
        let commandLine = ShellQuote.join(tokens)
        let inner = "cd /home/graft && exec env \(envAssignments) \(commandLine)"
        let argv = ["chroot", SclereidConstants.guestMountRoot, "/bin/sh", "-c", inner]
        let command = "( \(ShellQuote.join(argv)) < /dev/null > \(appLogGuestPath) 2>&1; echo \"\(token)=$?\" > /dev/ttyS0 ) &"
        let result = try console.run(command, timeout: 15)
        guard result.exitCode == 0 else {
            stateLock.lock()
            appExitToken = nil
            stateLock.unlock()
            throw GraftError.sessionFailed("无法启动应用（rc=\(result.exitCode)）。\n\(result.output.suffix(800))")
        }
    }

    /// Terminates QEMU and releases the runtime lock and temporary files.
    public func stop() {
        stateLock.lock()
        guard !stopped else {
            stateLock.unlock()
            return
        }
        stopped = true
        let currentProcess = process
        let currentConsole = console
        stateLock.unlock()

        if let currentConsole, currentProcess?.isRunning == true {
            try? currentConsole.write("poweroff\n")
        }
        let deadline = Date().addingTimeInterval(4)
        while let currentProcess, currentProcess.isRunning, Date() < deadline {
            usleep(100_000)
        }
        if let currentProcess, currentProcess.isRunning {
            currentProcess.terminate()
            let terminateDeadline = Date().addingTimeInterval(2)
            while currentProcess.isRunning && Date() < terminateDeadline {
                usleep(100_000)
            }
            if currentProcess.isRunning {
                kill(currentProcess.processIdentifier, SIGKILL)
            }
        }
        cleanupLocked()
        booted = false
    }
}
