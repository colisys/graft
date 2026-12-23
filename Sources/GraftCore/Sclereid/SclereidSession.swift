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
    public let privateClipboard: Bool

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
    private var ready = false
    private var writeFailure: Error?
    private var pendingRead: UInt32?

    public init(framePortPath: String, regionURL: URL, generation: UInt32, lane: SclereidLane,
                privateClipboard: Bool = false) throws {
        guard lane == .keyboard, (1...65535).contains(generation) else {
            throw SclereidProtocolError.incompatibleHello("KEYBOARD generation")
        }
        self.privateClipboard = privateClipboard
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
        stateLock.lock()
        let connectedAlready = fd >= 0
        let closed = stopped
        stateLock.unlock()
        guard !closed else { throw GraftError.sessionFailed("会话已关闭") }
        if connectedAlready { return }
        var address = try Self.unixAddress(path: framePortPath)
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            throw GraftError.sessionFailed("无法创建帧端口套接字：\(String(cString: strerror(errno)))")
        }
        var noSigPipe: Int32 = 1
        var sendTimeout = timeval(tv_sec: 5, tv_usec: 0)
        guard setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            close(socketFD)
            throw GraftError.sessionFailed("无法配置帧端口")
        }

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
        guard !stopped, fd < 0 else {
            stateLock.unlock()
            close(socketFD)
            throw GraftError.sessionFailed("会话已关闭或已连接")
        }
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
            stop()
            throw GraftError.sessionFailed("等待来宾桥握手超时")
        }
        handshakeSemaphore.signal()
        handshakeLock.lock()
        let result = handshakeResult
        handshakeLock.unlock()
        guard let result else {
            throw GraftError.sessionFailed("来宾桥未完成握手")
        }
        try result.get()
    }

    /// Clipboard commands require privateClipboard on both the session and bridge.
    /// A read can produce one matching .clipboardExport event, or no reply.
    public func send(_ command: SclereidHostCommand) throws {
        switch command {
        case .clipboardRead, .clipboardImport:
            guard privateClipboard else { throw SclereidProtocolError.malformed("private clipboard disabled") }
        default: break
        }
        let body = try SclereidWire.checkedEncode(command: command, generation: generation)
        try sendRaw(body, command: command)
    }

    public func stop() {
        finish(nil, notify: false)
    }

    private func finish(_ error: Error?, notify: Bool = true) {
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        let failure = writeFailure ?? error
        let currentFD = fd
        fd = -1
        let pointer = regionPointer
        regionPointer = nil
        let size = regionSize
        regionSize = 0
        stateLock.unlock()

        completeHandshake(.failure(failure ?? GraftError.sessionFailed("会话已关闭")))
        if currentFD >= 0 {
            shutdown(currentFD, SHUT_RDWR)
            // Wake blocked I/O first; never recycle a descriptor under a writer.
            writeLock.lock()
            close(currentFD)
            writeLock.unlock()
        }
        if let pointer {
            munmap(pointer, size)
        }
        if notify { onDisconnect?(failure) }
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
        let bufferScale = Int(scale)
        guard slotIndex >= 0, slotIndex < SclereidConstants.daxSlots else {
            throw GraftError.sessionFailed("帧槽位无效")
        }
        guard (1...2).contains(bufferScale), fullWidth > 0, fullHeight > 0,
              fullWidth <= SclereidConstants.maxSurfaceWidth,
              fullHeight <= SclereidConstants.maxSurfaceHeight else {
            throw GraftError.sessionFailed("帧尺寸超出容量")
        }
        let outWidth = cropWidth ?? fullWidth
        let outHeight = cropHeight ?? fullHeight
        guard cropX >= 0, cropY >= 0, outWidth > 0, outHeight > 0,
              cropX <= fullWidth - outWidth, cropY <= fullHeight - outHeight else {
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
        // shutdown() on the original wakes this duplicate, even during stop().
        stateLock.lock()
        let input = fd >= 0 ? dup(fd) : -1
        stateLock.unlock()
        guard input >= 0 else { return finish(GraftError.sessionFailed("帧端口未连接")) }
        defer { close(input) }
        do {
            guard let first = try readFrame(input, limit: SclereidConstants.maxMessageBytes) else {
                throw SclereidProtocolError.incompatibleHello("EOF")
            }
            let hello = try SclereidWireDecode.decodeHello(from: first)
            guard hello.generation == generation else { throw SclereidProtocolError.incompatibleHello("generation") }
            let limit = min(Int(hello.maxMessageBytes), SclereidConstants.maxMessageBytes)
            try sendRaw(SclereidWire.encodeReady(generation: generation, limit: UInt32(limit)), command: nil)
            stateLock.lock()
            messageLimit = limit
            ready = true
            stateLock.unlock()
            completeHandshake(.success(()))
            while let frame = try readFrame(input, limit: limit) {
                guard let record = try SclereidWireDecode.decodeGuestRecord(from: frame, generation: generation) else { continue }
                stateLock.lock()
                let closed = stopped
                if case .clipboardExport(let surface, _) = record.event {
                    guard privateClipboard, pendingRead == surface else {
                        stateLock.unlock()
                        throw SclereidProtocolError.malformed("unsolicited clipboard export")
                    }
                    pendingRead = nil
                }
                stateLock.unlock()
                if closed { return }
                onEvent?(record.event)
            }
            finish(nil)
        } catch {
            finish(error)
        }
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

    private func sendRaw(_ body: Data, command: SclereidHostCommand?) throws {
        writeLock.lock()
        stateLock.lock()
        let currentFD = fd
        guard currentFD >= 0, writeFailure == nil, ready == (command != nil) else {
            stateLock.unlock()
            writeLock.unlock()
            throw GraftError.sessionFailed("帧端口未就绪")
        }
        let limit = messageLimit
        if case .clipboardRead(let surface) = command { pendingRead = surface }
        stateLock.unlock()
        do {
            let frame = try SclereidWire.framed(body, limit: limit)
            try writeAll(frame, to: currentFD)
            writeLock.unlock()
        } catch {
            // A partial frame poisons the stream. Prevent a queued writer from
            // appending to it even when a UI callback ignores the thrown error.
            stateLock.lock()
            writeFailure = error
            stateLock.unlock()
            shutdown(currentFD, SHUT_RDWR)
            writeLock.unlock()
            finish(error)
            throw error
        }
    }

    private func writeAll(_ frame: Data, to currentFD: Int32) throws {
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

    private func readFrame(_ input: Int32, limit: Int) throws -> Data? {
        let header = try readExactly(4, from: input, allowEOF: true)
        if header.isEmpty { return nil }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0 else { throw SclereidProtocolError.malformed("empty frame") }
        guard length <= limit else { throw SclereidProtocolError.messageTooLarge(length) }
        return Data(try readExactly(length, from: input))
    }

    private func readExactly(_ count: Int, from currentFD: Int32, allowEOF: Bool = false) throws -> [UInt8] {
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
                if offset == 0 && allowEOF { return [] }
                throw SclereidProtocolError.malformed("truncated frame")
            }
            offset += Int(result)
        }
        return bytes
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
