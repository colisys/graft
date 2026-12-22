import Foundation
import Darwin

public struct SclereidFrameImage: Sendable {
    public let data: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scale: Int

    public var pointWidth: Int { max(1, pixelWidth / scale) }
    public var pointHeight: Int { max(1, pixelHeight / scale) }
}

/// Host end of the Sclereid frame port. It owns the Unix socket to QEMU's
/// virtio-serial socket and the read-only view of the DAX region.
public final class SclereidSession: @unchecked Sendable {
    public let framePortPath: String
    public let regionURL: URL
    public let generation: UInt32
    public let lane: SclereidLane

    public var onEvent: ((SclereidGuestEvent) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?

    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private let handshakeLock = NSLock()
    private let handshakeSemaphore = DispatchSemaphore(value: 0)
    private let readQueue = DispatchQueue(label: "app.graft.sclereid.session")
    private var handshakeResult: Result<Void, Error>?
    private var readStarted = false

    private var fd: Int32 = -1
    private var regionPointer: UnsafeMutableRawPointer?
    private var regionSize = 0
    private var messageLimit = SclereidConstants.maxMessageBytes
    private var stopped = false
    private var disconnectNotified = false

    public init(framePortPath: String, regionURL: URL, generation: UInt32, lane: SclereidLane) throws {
        self.framePortPath = framePortPath
        self.regionURL = regionURL
        self.generation = generation
        self.lane = lane

        let attrs = try FileManager.default.attributesOfItem(atPath: regionURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize >= SclereidConstants.daxRegionBytes else {
            throw GraftError.sessionFailed("DAX 区域文件大小异常")
        }
        let regionFD = open(regionURL.path, O_RDONLY)
        guard regionFD >= 0 else {
            throw GraftError.sessionFailed("无法打开 DAX 区域文件：\(String(cString: strerror(errno)))")
        }
        let mapped = mmap(nil, SclereidConstants.daxRegionBytes, PROT_READ, MAP_SHARED, regionFD, 0)
        close(regionFD)
        guard let mapped, mapped != MAP_FAILED else {
            throw GraftError.sessionFailed("无法映射 DAX 区域")
        }
        regionPointer = mapped
        regionSize = SclereidConstants.daxRegionBytes
    }

    deinit {
        stop()
    }

    public func connect(timeout: TimeInterval = 10) throws {
        guard fd < 0 else { return }
        var address = try Self.unixAddress(path: framePortPath)
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw GraftError.sessionFailed("无法创建帧端口套接字：\(String(cString: strerror(errno)))")
        }
        var noSigPipe: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let deadline = Date().addingTimeInterval(timeout)
        var connected = false
        while Date() < deadline {
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    Darwin.connect(socketFD, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if result == 0 {
                connected = true
                break
            }
            usleep(50_000)
        }
        guard connected else {
            close(socketFD)
            throw GraftError.sessionFailed("无法连接来宾帧端口：\(framePortPath)")
        }
        stateLock.lock()
        fd = socketFD
        stateLock.unlock()
    }

    public func startHandshake() {
        stateLock.lock()
        guard !readStarted, fd >= 0 else {
            stateLock.unlock()
            return
        }
        readStarted = true
        stateLock.unlock()
        readQueue.async { [weak self] in
            self?.readLoop()
        }
    }

    public func waitForHandshake(timeout: TimeInterval) throws {
        let waitResult = handshakeSemaphore.wait(timeout: .now() + timeout)
        guard waitResult == .success else {
            throw GraftError.sessionFailed("等待来宾桥握手超时")
        }
        handshakeLock.lock()
        let result = handshakeResult
        handshakeLock.unlock()
        guard let result else {
            throw GraftError.sessionFailed("来宾桥未完成握手")
        }
        try result.get()
    }

    public func send(_ command: SclereidHostCommand) throws {
        let body = SclereidWire.encode(command: command, generation: generation)
        try sendRaw(body)
    }

    public func stop() {
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        let currentFD = fd
        fd = -1
        let pointer = regionPointer
        regionPointer = nil
        let size = regionSize
        regionSize = 0
        stateLock.unlock()

        completeHandshake(.failure(GraftError.sessionFailed("会话已关闭")))
        if currentFD >= 0 {
            shutdown(currentFD, SHUT_RDWR)
            close(currentFD)
        }
        if let pointer {
            munmap(pointer, size)
        }
    }

    /// Copies the requested pixel rectangle out of a DAX slot. The caller must
    /// keep the slot unacknowledged until it no longer needs the returned data;
    /// this copy is self-contained so the slot may be acked afterwards.
    public func copyFrameImage(
        slot: UInt32,
        width: UInt32,
        height: UInt32,
        scale: UInt32,
        cropX: Int = 0,
        cropY: Int = 0,
        cropWidth: Int? = nil,
        cropHeight: Int? = nil
    ) throws -> SclereidFrameImage {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let pointer = regionPointer else {
            throw GraftError.sessionFailed("DAX 区域已关闭")
        }
        let slotIndex = Int(slot)
        let fullWidth = Int(width)
        let fullHeight = Int(height)
        let bufferScale = max(1, min(2, Int(scale)))
        guard slotIndex >= 0, slotIndex < SclereidConstants.daxSlots else {
            throw GraftError.sessionFailed("帧槽位无效")
        }
        guard fullWidth > 0, fullHeight > 0,
              fullWidth <= SclereidConstants.maxSurfaceWidth,
              fullHeight <= SclereidConstants.maxSurfaceHeight else {
            throw GraftError.sessionFailed("帧尺寸超出容量")
        }
        let outWidth = cropWidth ?? fullWidth
        let outHeight = cropHeight ?? fullHeight
        guard cropX >= 0, cropY >= 0, outWidth > 0, outHeight > 0,
              cropX + outWidth <= fullWidth, cropY + outHeight <= fullHeight else {
            throw GraftError.sessionFailed("裁剪区域无效")
        }
        let sourceBytes = fullWidth * fullHeight * 4
        let offset = slotIndex * SclereidConstants.daxSlotRange + SclereidConstants.daxPrefix
        guard offset >= 0, offset + sourceBytes <= regionSize else {
            throw GraftError.sessionFailed("DAX 帧偏移越界")
        }
        let source = pointer.advanced(by: offset)
        let outputBytes = outWidth * outHeight * 4
        var output = Data(count: outputBytes)
        if cropX == 0, cropY == 0, outWidth == fullWidth, outHeight == fullHeight {
            output.withUnsafeMutableBytes { destination in
                destination.baseAddress?.copyMemory(from: source, byteCount: outputBytes)
            }
        } else {
            let sourceStride = fullWidth * 4
            let destinationStride = outWidth * 4
            output.withUnsafeMutableBytes { destination in
                guard let base = destination.baseAddress else { return }
                for row in 0..<outHeight {
                    let sourceRow = source.advanced(by: (cropY + row) * sourceStride + cropX * 4)
                    base.advanced(by: row * destinationStride).copyMemory(from: sourceRow, byteCount: destinationStride)
                }
            }
        }
        return SclereidFrameImage(
            data: output,
            pixelWidth: outWidth,
            pixelHeight: outHeight,
            scale: bufferScale
        )
    }

    // MARK: - Transport

    private func readLoop() {
        do {
            try performHandshake()
            completeHandshake(.success(()))
            while true {
                stateLock.lock()
                let isStopped = stopped
                let currentFD = fd
                stateLock.unlock()
                if isStopped || currentFD < 0 { return }
                let frame = try readFrame(limit: messageLimit)
                let record = try SclereidWireDecode.decodeGuestRecord(from: frame)
                guard record.generation == generation else {
                    throw GraftError.sessionFailed("来宾桥 generation 不匹配")
                }
                try validate(record.event)
                onEvent?(record.event)
            }
        } catch {
            stateLock.lock()
            let isStopped = stopped
            stateLock.unlock()
            completeHandshake(.failure(error))
            if !isStopped {
                notifyDisconnect(error)
            }
        }
    }

    private func performHandshake() throws {
        let header = try readExactly(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= SclereidConstants.maxMessageBytes else {
            throw GraftError.sessionFailed("来宾桥握手帧长度无效")
        }
        let body = Data(try readExactly(length))
        let hello = try SclereidWireDecode.decodeHello(from: body)
        guard hello.major == SclereidProtocol.majorVersion else {
            throw GraftError.sessionFailed("来宾桥协议版本不兼容")
        }
        guard hello.generation == generation else {
            throw GraftError.sessionFailed("来宾桥会话 generation 不匹配")
        }
        guard hello.lane == lane.rawValue else {
            throw GraftError.sessionFailed("来宾桥通道不匹配")
        }
        guard hello.requiredCapabilities == SclereidProtocol.profileCapability else {
            throw GraftError.sessionFailed("来宾桥缺少必需协议能力")
        }
        guard hello.format == SclereidProtocol.bgra8888Format else {
            throw GraftError.sessionFailed("来宾桥像素格式不兼容")
        }
        guard hello.maxMessageBytes >= SclereidProtocol.minimumMessageBytes else {
            throw GraftError.sessionFailed("来宾桥消息上限过小")
        }
        messageLimit = min(Int(hello.maxMessageBytes), SclereidConstants.maxMessageBytes)
        let ready = SclereidWire.encodeReady(
            generation: generation,
            limit: UInt32(messageLimit)
        )
        try sendRaw(ready)
    }

    private func completeHandshake(_ result: Result<Void, Error>) {
        handshakeLock.lock()
        let shouldSignal: Bool
        if handshakeResult == nil {
            handshakeResult = result
            shouldSignal = true
        } else {
            shouldSignal = false
        }
        handshakeLock.unlock()
        if shouldSignal {
            handshakeSemaphore.signal()
        }
    }

    private func notifyDisconnect(_ error: Error?) {
        handshakeLock.lock()
        if disconnectNotified {
            handshakeLock.unlock()
            return
        }
        disconnectNotified = true
        handshakeLock.unlock()
        onDisconnect?(error)
    }

    private func sendRaw(_ body: Data) throws {
        guard body.count <= messageLimit else {
            throw GraftError.sessionFailed("帧超过协议消息上限")
        }
        writeLock.lock()
        defer { writeLock.unlock() }
        stateLock.lock()
        let currentFD = fd
        stateLock.unlock()
        guard currentFD >= 0 else {
            throw GraftError.sessionFailed("帧端口未连接")
        }
        var frame = Data(capacity: 4 + body.count)
        var length = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        try frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let result = Darwin.send(currentFD, base.advanced(by: sent), raw.count - sent, 0)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw GraftError.sessionFailed("写入帧端口失败：\(String(cString: strerror(errno)))")
                }
                if result == 0 {
                    throw GraftError.sessionFailed("帧端口已关闭")
                }
                sent += result
            }
        }
    }

    private func readFrame(limit: Int) throws -> Data {
        let header = try readExactly(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= limit else {
            throw GraftError.sessionFailed("来宾帧长度无效")
        }
        return Data(try readExactly(length))
    }

    private func readExactly(_ count: Int) throws -> [UInt8] {
        stateLock.lock()
        let currentFD = fd
        stateLock.unlock()
        guard currentFD >= 0 else {
            throw GraftError.sessionFailed("帧端口未连接")
        }
        var bytes = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let result: ssize_t = bytes.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return 0 }
                return recv(currentFD, base.advanced(by: offset), count - offset, 0)
            }
            if result < 0 {
                if errno == EINTR { continue }
                throw GraftError.sessionFailed("读取帧端口失败：\(String(cString: strerror(errno)))")
            }
            if result == 0 {
                throw GraftError.sessionFailed("来宾帧端口已关闭")
            }
            offset += Int(result)
        }
        return bytes
    }

    private func validate(_ event: SclereidGuestEvent) throws {
        func requireSurface(_ surface: UInt32) throws {
            guard (surface >> 16) == generation, (surface & 0xFFFF) != 0 else {
                throw GraftError.sessionFailed("来宾 surface 标识无效")
            }
        }
        switch event {
        case .open(let surface), .closed(let surface), .unmap(let surface):
            try requireSurface(surface)
        case .popupPlacement(let surface, let parent, _, _, _, _):
            try requireSurface(surface)
            try requireSurface(parent)
        case .popupOffset(let surface, let parent, _, _, _, _):
            try requireSurface(surface)
            try requireSurface(parent)
        case .pixels(let surface, _, _, _, _, _):
            try requireSurface(surface)
        case .rootPixels(let surface, _, _, _, _, _, _, _, _, _, _):
            try requireSurface(surface)
        case .sizeLimits(let surface, _, _, _, _):
            try requireSurface(surface)
        case .clipboardExport(let surface, _):
            try requireSurface(surface)
        case .capacity, .done, .error, .unknown:
            break
        }
    }

    private static func unixAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < pathCapacity else {
            throw GraftError.sessionFailed("套接字路径过长：\(path)")
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { destination in
                destination.initialize(repeating: 0, count: pathCapacity)
                for (index, byte) in bytes.enumerated() {
                    destination[index] = CChar(bitPattern: byte)
                }
            }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
}
