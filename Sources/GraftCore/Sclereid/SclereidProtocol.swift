import Foundation

public enum SclereidProtocolError: Error, LocalizedError, Sendable {
    case malformed(String)
    case incompatibleHello(String)
    case guestError(UInt32)
    case messageTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .malformed(let detail): return "Sclereid 协议数据无效：\(detail)"
        case .incompatibleHello(let detail): return "Sclereid 会话握手不兼容：\(detail)"
        case .guestError(let reason): return "Sclereid 来宾桥报告错误（\(reason)）"
        case .messageTooLarge(let size): return "Sclereid 协议消息过大：\(size) 字节"
        }
    }
}

public enum SclereidProtocol {
    public static let majorVersion = SclereidConstants.protocolVersion
    public static let profileCapability = SclereidConstants.protocolProfile
    public static let bgra8888Format: UInt32 = 1
    static func checkSurface(_ id: UInt32, generation: UInt32) throws {
        guard id >> 16 == generation, id & 0xffff != 0 else {
            throw SclereidProtocolError.malformed("surface generation")
        }
    }

    static func checkText(_ text: Data) throws {
        guard text.count <= 96, !text.contains(0), String(data: text, encoding: .utf8) != nil else {
            throw SclereidProtocolError.malformed("clipboard UTF-8")
        }
    }

    public static let minimumMessageBytes: UInt32 = 128
}

public enum SclereidLane: UInt32, Sendable {
    case unknown = 0
    case shared = 1
    case keyboard = 2
    case oneshot = 3
    case animation = 4
    case weston = 5
    case popup = 6
}

public struct SclereidHello: Sendable, Equatable {
    public var major: UInt32
    public var generation: UInt32
    public var requiredCapabilities: UInt32
    public var format: UInt32
    public var maxMessageBytes: UInt32
    public var lane: UInt32
}

public struct SclereidGuestRecord: Sendable, Equatable {
    public var generation: UInt32
    public var event: SclereidGuestEvent
}

public enum SclereidGuestEvent: Sendable, Equatable {
    case open(surface: UInt32)
    case closed(surface: UInt32)
    case unmap(surface: UInt32)
    case popupPlacement(surface: UInt32, parent: UInt32, x: Int32, y: Int32, width: UInt32, height: UInt32)
    case popupOffset(surface: UInt32, parent: UInt32, x: Int32, y: Int32, deltaX: Int32, deltaY: Int32)
    case pixels(surface: UInt32, sequence: UInt32, slot: UInt32, width: UInt32, height: UInt32, scale: UInt32)
    case rootPixels(surface: UInt32, sequence: UInt32, slot: UInt32, width: UInt32, height: UInt32,
                    scale: UInt32, x: Int32, y: Int32, contentWidth: UInt32, contentHeight: UInt32,
                    configureGeneration: UInt32)
    case sizeLimits(surface: UInt32, minWidth: UInt32, minHeight: UInt32, maxWidth: UInt32, maxHeight: UInt32)
    case move(surface: UInt32, pressID: UInt32)
    case capacity(width: UInt32, height: UInt32, scale: UInt32)
    case clipboardExport(surface: UInt32, text: Data)
    case done
    case error(reason: UInt32)
    case unknown(field: UInt32)
}

public enum SclereidHostCommand: Sendable, Equatable {
    case stop
    case surfaceAck(surface: UInt32, sequence: UInt32)
    case workArea(surface: UInt32, x: Int32, y: Int32, width: UInt32, height: UInt32)
    case motion(surface: UInt32, x: Int32, y: Int32)
    case focus(surface: UInt32)
    case blur(surface: UInt32)
    case key(surface: UInt32, code: UInt32, down: Bool)
    case leftButton(surface: UInt32, down: Bool, pressID: UInt32)
    case pointerButton(surface: UInt32, code: UInt32, down: Bool)
    case rightDown(surface: UInt32, x: Int32, y: Int32)
    case rightUp(surface: UInt32, x: Int32, y: Int32)
    case scroll(surface: UInt32, dx120: Int32, dy120: Int32)
    case resize(surface: UInt32, width: UInt32, height: UInt32)
    case close(surface: UInt32)
    case clipboardRead(surface: UInt32)
    case clipboardImport(surface: UInt32, text: Data)
}

// MARK: - Protobuf primitives

private struct ProtoWriter {
    var data = Data()

    mutating func varint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7f) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func tag(_ field: UInt32, wire: UInt32) {
        varint(UInt64(field << 3 | wire))
    }

    mutating func uint32(_ field: UInt32, _ value: UInt32) {
        guard value != 0 else { return }
        tag(field, wire: 0)
        varint(UInt64(value))
    }

    mutating func bool(_ field: UInt32, _ value: Bool) {
        uint32(field, value ? 1 : 0)
    }

    mutating func sint32(_ field: UInt32, _ value: Int32) {
        guard value != 0 else { return }
        tag(field, wire: 0)
        let u = UInt32(bitPattern: value)
        let encoded = (u << 1) ^ UInt32(bitPattern: value >> 31)
        varint(UInt64(encoded))
    }

    mutating func bytes(_ field: UInt32, _ value: Data) {
        tag(field, wire: 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func message(_ field: UInt32, _ body: Data) {
        bytes(field, body)
    }
}

private struct ProtoReader {
    let bytes: [UInt8]
    var index = 0

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var isAtEnd: Bool { index >= bytes.count }

    // All keys, lengths and scalar values in this profile fit uint32.
    mutating func readVarint() throws -> UInt32 {
        var value: UInt32 = 0
        for shift in stride(from: 0, through: 28, by: 7) {
            guard !isAtEnd else { throw SclereidProtocolError.malformed("truncated varint") }
            let byte = bytes[index]
            index += 1
            guard (shift < 28 || byte < 16), shift == 0 || byte != 0 else {
                throw SclereidProtocolError.malformed("invalid uint32")
            }
            value |= UInt32(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw SclereidProtocolError.malformed("varint overflow")
    }

    mutating func readBytes() throws -> Data {
        let size = Int(try readVarint())
        guard size <= bytes.count - index else { throw SclereidProtocolError.malformed("truncated payload") }
        defer { index += size }
        return Data(bytes[index..<(index + size)])
    }
}

// MARK: - Encoding host commands

public enum SclereidWire {
    public static func encodeReady(generation: UInt32, limit: UInt32) -> Data {
        guard (1...65535).contains(generation), limit >= SclereidProtocol.minimumMessageBytes,
              limit <= SclereidConstants.maxMessageBytes else { return Data() }
        var ready = ProtoWriter()
        ready.uint32(1, SclereidConstants.protocolVersion)
        ready.uint32(2, generation)
        ready.uint32(3, SclereidConstants.protocolProfile)
        ready.uint32(4, 1) // BGRA8888
        ready.uint32(5, limit)
        ready.uint32(6, SclereidLane.keyboard.rawValue)
        var record = ProtoWriter()
        record.message(2, ready.data)
        return record.data
    }

    public static func encode(command: SclereidHostCommand, generation: UInt32) -> Data {
        // Preserve the original nonthrowing API. Invalid input cannot produce a frame.
        (try? checkedEncode(command: command, generation: generation)) ?? Data()
    }

    public static func checkedEncode(command: SclereidHostCommand, generation: UInt32) throws -> Data {
        guard (1...65535).contains(generation) else { throw SclereidProtocolError.malformed("generation") }
        var payload = ProtoWriter()
        func target(_ surface: UInt32) throws {
            try SclereidProtocol.checkSurface(surface, generation: generation)
            payload.uint32(1, surface)
        }
        func dimensions(_ width: UInt32, _ height: UInt32) throws {
            guard width > 0, height > 0, width <= Int32.max, height <= Int32.max else {
                throw SclereidProtocolError.malformed("dimensions")
            }
        }
        let field: UInt32
        switch command {
        case .stop:
            field = 18
        case .surfaceAck(let surface, let sequence):
            field = 19
            guard sequence > 0 else { throw SclereidProtocolError.malformed("ACK sequence") }
            try target(surface)
            payload.uint32(2, sequence)
        case .workArea(let surface, let x, let y, let width, let height):
            field = 25
            try dimensions(width, height)
            try target(surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
            payload.uint32(4, width)
            payload.uint32(5, height)
        case .motion(let surface, let x, let y):
            field = 26
            try target(surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .focus(let surface):
            field = 27
            try target(surface)
        case .blur(let surface):
            field = 28
            try target(surface)
        case .key(let surface, let code, let down):
            field = 29
            guard (1...767).contains(code) else { throw SclereidProtocolError.malformed("evdev key code") }
            try target(surface)
            payload.uint32(2, code)
            payload.bool(3, down)
        case .leftButton(let surface, let down, let pressID):
            field = 31
            guard pressID <= Int32.max else { throw SclereidProtocolError.malformed("left press ID") }
            try target(surface)
            payload.bool(2, down)
            payload.uint32(3, pressID)
        case .pointerButton(let surface, let code, let down):
            field = 32
            guard (272...287).contains(code) else { throw SclereidProtocolError.malformed("evdev button code") }
            try target(surface)
            payload.uint32(2, code)
            payload.bool(3, down)
        case .rightDown(let surface, let x, let y):
            field = 33
            try target(surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .rightUp(let surface, let x, let y):
            field = 34
            try target(surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .scroll(let surface, let dx120, let dy120):
            field = 36
            guard dx120 != 0 || dy120 != 0 else { throw SclereidProtocolError.malformed("empty scroll") }
            try target(surface)
            payload.sint32(2, dx120)
            payload.sint32(3, dy120)
        case .resize(let surface, let width, let height):
            field = 37
            try dimensions(width, height)
            try target(surface)
            payload.uint32(2, width)
            payload.uint32(3, height)
        case .close(let surface):
            field = 38
            try target(surface)
        case .clipboardRead(let surface):
            field = 40
            try target(surface)
        case .clipboardImport(let surface, let text):
            field = 41
            try target(surface)
            try SclereidProtocol.checkText(text)
            if !text.isEmpty { payload.bytes(2, text) }
        }
        var record = ProtoWriter()
        record.uint32(3, generation)
        record.message(field, payload.data)
        return record.data
    }

    /// Adds the four-byte big-endian frame prefix and enforces the negotiated limit.
    public static func framed(_ body: Data, limit: Int) throws -> Data {
        guard !body.isEmpty else { throw SclereidProtocolError.malformed("empty frame") }
        guard body.count <= min(limit, SclereidConstants.maxMessageBytes) else {
            throw SclereidProtocolError.messageTooLarge(body.count)
        }
        var out = Data(capacity: body.count + 4)
        let size = UInt32(body.count).bigEndian
        withUnsafeBytes(of: size) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }
}

// MARK: - Decoding guest records

public enum SclereidWireDecode {
    private static func envelope(_ data: Data) throws -> (UInt32, UInt32, Data) {
        guard data.count <= SclereidConstants.maxMessageBytes else {
            throw SclereidProtocolError.messageTooLarge(data.count)
        }
        var reader = ProtoReader(data)
        var generation: UInt32?
        var payload: (UInt32, Data)?
        while !reader.isAtEnd {
            let key = try reader.readVarint()
            if key == 24, generation == nil {
                generation = try reader.readVarint()
            } else if key & 7 == 2, key >> 3 != 0, key >> 3 != 3, payload == nil {
                payload = (key >> 3, try reader.readBytes())
            } else {
                throw SclereidProtocolError.malformed("invalid or duplicate Session field")
            }
        }
        guard let payload else { throw SclereidProtocolError.malformed("missing payload") }
        return (generation ?? 0, payload.0, payload.1)
    }

    // KEYBOARD payloads use consecutive scalar fields except ClipboardText.text.
    // Index by schema field number; absent proto3 scalars default to zero.
    private struct Fields {
        var values: [UInt32]
        var text = Data()
        subscript(_ i: Int) -> UInt32 { values[i] }
        func signed(_ i: Int) -> Int32 {
            let raw = self[i]
            return Int32(bitPattern: (raw >> 1) ^ (0 &- (raw & 1)))
        }

        init(_ data: Data, count: Int, clipboard: Bool = false) throws {
            values = Array(repeating: 0, count: count + 1)
            var reader = ProtoReader(data)
            var seen = Set<Int>()
            while !reader.isAtEnd {
                let key = try reader.readVarint()
                let i = Int(key >> 3)
                guard i > 0, i <= count, seen.insert(i).inserted else {
                    throw SclereidProtocolError.malformed("invalid or duplicate payload field")
                }
                if clipboard && i == 2 {
                    guard key & 7 == 2 else { throw SclereidProtocolError.malformed("clipboard wire type") }
                    text = try reader.readBytes()
                    try SclereidProtocol.checkText(text)
                } else {
                    guard key & 7 == 0 else { throw SclereidProtocolError.malformed("scalar wire type") }
                    values[i] = try reader.readVarint()
                }
            }
        }
    }

    public static func decodeHello(from data: Data) throws -> SclereidHello {
        let (generation, field, body) = try envelope(data)
        guard generation == 0, field == 1 else { throw SclereidProtocolError.incompatibleHello("Session") }
        let m = try Fields(body, count: 6)
        guard m[1] == SclereidProtocol.majorVersion, (1...65535).contains(m[2]),
              m[3] == SclereidProtocol.profileCapability, m[4] == SclereidProtocol.bgra8888Format,
              m[5] >= SclereidProtocol.minimumMessageBytes, m[6] == SclereidLane.keyboard.rawValue else {
            throw SclereidProtocolError.incompatibleHello("KEYBOARD v2")
        }
        return SclereidHello(major: m[1], generation: m[2], requiredCapabilities: m[3],
                             format: m[4], maxMessageBytes: m[5], lane: m[6])
    }

    public static func decodeGuestRecord(from data: Data) throws -> SclereidGuestRecord {
        guard let record = try decodeGuestRecord(from: data, generation: nil) else {
            throw SclereidProtocolError.malformed("generation")
        }
        return record
    }

    /// A nil result means a stale envelope, including an old terminal Error.
    public static func decodeGuestRecord(from data: Data, generation expected: UInt32?) throws -> SclereidGuestRecord? {
        let (generation, field, body) = try envelope(data)
        let current = expected ?? generation
        guard (1...65535).contains(current), generation > 0, generation <= current else {
            throw SclereidProtocolError.malformed("generation")
        }
        let count: Int
        switch field {
        case 4, 5, 6, 39: count = 1
        case 7, 9: count = 6
        case 10: count = 11
        case 11, 42: count = 2
        case 12: count = 3
        case 17: count = 0
        case 43: count = 5
        default: throw SclereidProtocolError.malformed("unexpected KEYBOARD event \(field)")
        }
        guard generation == current else { return nil }
        let m = try Fields(body, count: count, clipboard: field == 42)
        if field != 12 && field != 17 && field != 39 {
            try SclereidProtocol.checkSurface(m[1], generation: generation)
        }
        func checkFrame(_ w: UInt32, _ h: UInt32, _ scale: UInt32) throws {
            guard w > 0, h > 0, w <= SclereidConstants.maxSurfaceWidth, h <= SclereidConstants.maxSurfaceHeight,
                  (1...2).contains(scale), w % scale == 0, h % scale == 0 else {
                throw SclereidProtocolError.malformed("frame dimensions")
            }
        }
        let event: SclereidGuestEvent
        switch field {
        case 4: event = .open(surface: m[1])
        case 5: event = .closed(surface: m[1])
        case 6: event = .unmap(surface: m[1])
        case 7:
            try SclereidProtocol.checkSurface(m[2], generation: generation)
            guard m[1] != m[2] else { throw SclereidProtocolError.malformed("popup parent") }
            try checkFrame(m[5], m[6], 1)
            event = .popupPlacement(surface: m[1], parent: m[2], x: m.signed(3), y: m.signed(4), width: m[5], height: m[6])
        case 9, 10:
            try checkFrame(m[4], m[5], m[6])
            guard m[2] > 0, m[3] < SclereidConstants.daxSlots else { throw SclereidProtocolError.malformed("sequence/slot") }
            if field == 9 {
                event = .pixels(surface: m[1], sequence: m[2], slot: m[3], width: m[4], height: m[5], scale: m[6])
            } else {
                let x = m.signed(7), y = m.signed(8)
                guard x >= 0, y >= 0, m[9] > 0, m[10] > 0,
                      Int(x) + Int(m[9]) <= Int(m[4] / m[6]), Int(y) + Int(m[10]) <= Int(m[5] / m[6]) else {
                    throw SclereidProtocolError.malformed("root geometry")
                }
                event = .rootPixels(surface: m[1], sequence: m[2], slot: m[3], width: m[4], height: m[5], scale: m[6],
                                    x: x, y: y, contentWidth: m[9], contentHeight: m[10], configureGeneration: m[11])
            }
        case 11:
            guard m[2] > 0, m[2] <= Int32.max else { throw SclereidProtocolError.malformed("move press ID") }
            event = .move(surface: m[1], pressID: m[2])
        case 12:
            try checkFrame(m[1], m[2], m[3])
            event = .capacity(width: m[1], height: m[2], scale: m[3])
        case 17: event = .done
        case 39:
            guard (1...4).contains(m[1]) else { throw SclereidProtocolError.malformed("fault reason") }
            throw SclereidProtocolError.guestError(m[1])
        case 42: event = .clipboardExport(surface: m[1], text: m.text)
        case 43:
            guard m.values[2...].allSatisfy({ $0 <= Int32.max }),
                  m[4] == 0 || m[2] <= m[4], m[5] == 0 || m[3] <= m[5] else {
                throw SclereidProtocolError.malformed("size limits")
            }
            event = .sizeLimits(surface: m[1], minWidth: m[2], minHeight: m[3], maxWidth: m[4], maxHeight: m[5])
        default: throw SclereidProtocolError.malformed("unexpected event")
        }
        return SclereidGuestRecord(generation: generation, event: event)
    }
}
