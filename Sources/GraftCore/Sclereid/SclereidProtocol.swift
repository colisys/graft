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
        tag(field, wire: 0)
        varint(UInt64(value))
    }

    mutating func bool(_ field: UInt32, _ value: Bool) {
        tag(field, wire: 0)
        varint(value ? 1 : 0)
    }

    mutating func sint32(_ field: UInt32, _ value: Int32) {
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

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard index < bytes.count else {
                throw SclereidProtocolError.malformed("截断的 varint")
            }
            let byte = bytes[index]
            index += 1
            if shift >= 70 {
                throw SclereidProtocolError.malformed("varint 过长")
            }
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    mutating func nextField() throws -> (number: UInt32, wire: UInt32)? {
        guard !isAtEnd else { return nil }
        let key = try readVarint()
        let number = UInt32(truncatingIfNeeded: key >> 3)
        let wire = UInt32(truncatingIfNeeded: key & 0x7)
        guard number != 0 else {
            throw SclereidProtocolError.malformed("字段编号为 0")
        }
        return (number, wire)
    }

    mutating func readUInt32(wire: UInt32) throws -> UInt32 {
        guard wire == 0 else {
            throw SclereidProtocolError.malformed("字段类型应为 varint")
        }
        return UInt32(truncatingIfNeeded: try readVarint())
    }

    mutating func readSInt32(wire: UInt32) throws -> Int32 {
        let raw = try readUInt32(wire: wire)
        return Int32(bitPattern: (raw >> 1) ^ (0 &- (raw & 1)))
    }

    mutating func readBytes(wire: UInt32) throws -> Data {
        guard wire == 2 else {
            throw SclereidProtocolError.malformed("字段类型应为 length-delimited")
        }
        let size = try readVarint()
        guard size <= UInt64(bytes.count - index) else {
            throw SclereidProtocolError.malformed("字段长度越界")
        }
        let start = index
        index += Int(size)
        return Data(bytes[start..<index])
    }

    mutating func skip(wire: UInt32) throws {
        switch wire {
        case 0:
            _ = try readVarint()
        case 1:
            guard bytes.count - index >= 8 else {
                throw SclereidProtocolError.malformed("截断的 fixed64")
            }
            index += 8
        case 2:
            let size = try readVarint()
            guard size <= UInt64(bytes.count - index) else {
                throw SclereidProtocolError.malformed("截断的 length-delimited")
            }
            index += Int(size)
        case 5:
            guard bytes.count - index >= 4 else {
                throw SclereidProtocolError.malformed("截断的 fixed32")
            }
            index += 4
        default:
            throw SclereidProtocolError.malformed("未知 wire type \(wire)")
        }
    }
}

// MARK: - Encoding host commands

public enum SclereidWire {
    public static func encodeReady(generation: UInt32, limit: UInt32) -> Data {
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
        var payload = ProtoWriter()
        let field: UInt32
        switch command {
        case .stop:
            field = 18
        case .surfaceAck(let surface, let sequence):
            field = 19
            payload.uint32(1, surface)
            payload.uint32(2, sequence)
        case .workArea(let surface, let x, let y, let width, let height):
            field = 25
            payload.uint32(1, surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
            payload.uint32(4, width)
            payload.uint32(5, height)
        case .motion(let surface, let x, let y):
            field = 26
            payload.uint32(1, surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .focus(let surface):
            field = 27
            payload.uint32(1, surface)
        case .blur(let surface):
            field = 28
            payload.uint32(1, surface)
        case .key(let surface, let code, let down):
            field = 29
            payload.uint32(1, surface)
            payload.uint32(2, code)
            payload.bool(3, down)
        case .leftButton(let surface, let down, let pressID):
            field = 31
            payload.uint32(1, surface)
            payload.bool(2, down)
            payload.uint32(3, pressID)
        case .pointerButton(let surface, let code, let down):
            field = 32
            payload.uint32(1, surface)
            payload.uint32(2, code)
            payload.bool(3, down)
        case .rightDown(let surface, let x, let y):
            field = 33
            payload.uint32(1, surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .rightUp(let surface, let x, let y):
            field = 34
            payload.uint32(1, surface)
            payload.sint32(2, x)
            payload.sint32(3, y)
        case .scroll(let surface, let dx120, let dy120):
            field = 36
            payload.uint32(1, surface)
            payload.sint32(2, dx120)
            payload.sint32(3, dy120)
        case .resize(let surface, let width, let height):
            field = 37
            payload.uint32(1, surface)
            payload.uint32(2, width)
            payload.uint32(3, height)
        case .close(let surface):
            field = 38
            payload.uint32(1, surface)
        case .clipboardRead(let surface):
            field = 40
            payload.uint32(1, surface)
        case .clipboardImport(let surface, let text):
            field = 41
            payload.uint32(1, surface)
            payload.bytes(2, text)
        }
        var record = ProtoWriter()
        record.uint32(3, generation)
        record.message(field, payload.data)
        return record.data
    }

    /// Adds the four-byte big-endian frame prefix and enforces the negotiated limit.
    public static func framed(_ body: Data, limit: Int) throws -> Data {
        guard !body.isEmpty, body.count <= limit else {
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
    public static func decodeHello(from data: Data) throws -> SclereidHello {
        var reader = ProtoReader(data)
        var envelopeGeneration: UInt32 = 0
        var helloBody: Data?
        while let field = try reader.nextField() {
            switch (field.number, field.wire) {
            case (3, 0):
                envelopeGeneration = try reader.readUInt32(wire: field.wire)
            case (1, 2):
                helloBody = try reader.readBytes(wire: field.wire)
            default:
                try reader.skip(wire: field.wire)
            }
        }
        guard envelopeGeneration == 0 else {
            throw SclereidProtocolError.incompatibleHello("Hello 记录带有非零 envelope generation")
        }
        guard let helloBody else {
            throw SclereidProtocolError.incompatibleHello("首包不是 Hello")
        }
        var body = ProtoReader(helloBody)
        var hello = SclereidHello(major: 0, generation: 0, requiredCapabilities: 0, format: 0, maxMessageBytes: 0, lane: 0)
        while let field = try body.nextField() {
            switch (field.number, field.wire) {
            case (1, 0): hello.major = try body.readUInt32(wire: field.wire)
            case (2, 0): hello.generation = try body.readUInt32(wire: field.wire)
            case (3, 0): hello.requiredCapabilities = try body.readUInt32(wire: field.wire)
            case (4, 0): hello.format = try body.readUInt32(wire: field.wire)
            case (5, 0): hello.maxMessageBytes = try body.readUInt32(wire: field.wire)
            case (6, 0): hello.lane = try body.readUInt32(wire: field.wire)
            default: try body.skip(wire: field.wire)
            }
        }
        return hello
    }

    public static func decodeGuestRecord(from data: Data) throws -> SclereidGuestRecord {
        var reader = ProtoReader(data)
        var generation: UInt32 = 0
        var payloadField: UInt32?
        var payloadBody: Data?
        while let field = try reader.nextField() {
            switch (field.number, field.wire) {
            case (3, 0):
                generation = try reader.readUInt32(wire: field.wire)
            case (_, 2) where field.number != 3:
                payloadField = field.number
                payloadBody = try reader.readBytes(wire: field.wire)
            default:
                try reader.skip(wire: field.wire)
            }
        }
        guard let payloadField, let payloadBody else {
            throw SclereidProtocolError.malformed("缺少会话 payload")
        }
        let event = try decodeEvent(field: payloadField, body: payloadBody)
        if case .error(let reason) = event {
            throw SclereidProtocolError.guestError(reason)
        }
        return SclereidGuestRecord(generation: generation, event: event)
    }

    private static func decodeEvent(field: UInt32, body: Data) throws -> SclereidGuestEvent {
        var reader = ProtoReader(body)
        switch field {
        case 4, 5, 6:
            var surface: UInt32 = 0
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): surface = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            switch field {
            case 4: return .open(surface: surface)
            case 5: return .closed(surface: surface)
            default: return .unmap(surface: surface)
            }
        case 7:
            var m = PopupPlacementFields()
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): m.surface = try reader.readUInt32(wire: f.wire)
                case (2, 0): m.parent = try reader.readUInt32(wire: f.wire)
                case (3, 0): m.x = try reader.readSInt32(wire: f.wire)
                case (4, 0): m.y = try reader.readSInt32(wire: f.wire)
                case (5, 0): m.width = try reader.readUInt32(wire: f.wire)
                case (6, 0): m.height = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .popupPlacement(surface: m.surface, parent: m.parent, x: m.x, y: m.y, width: m.width, height: m.height)
        case 8:
            var m = PopupOffsetFields()
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): m.surface = try reader.readUInt32(wire: f.wire)
                case (2, 0): m.parent = try reader.readUInt32(wire: f.wire)
                case (3, 0): m.x = try reader.readSInt32(wire: f.wire)
                case (4, 0): m.y = try reader.readSInt32(wire: f.wire)
                case (5, 0): m.deltaX = try reader.readSInt32(wire: f.wire)
                case (6, 0): m.deltaY = try reader.readSInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .popupOffset(surface: m.surface, parent: m.parent, x: m.x, y: m.y, deltaX: m.deltaX, deltaY: m.deltaY)
        case 9:
            var m = PixelsFields()
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): m.surface = try reader.readUInt32(wire: f.wire)
                case (2, 0): m.sequence = try reader.readUInt32(wire: f.wire)
                case (3, 0): m.slot = try reader.readUInt32(wire: f.wire)
                case (4, 0): m.width = try reader.readUInt32(wire: f.wire)
                case (5, 0): m.height = try reader.readUInt32(wire: f.wire)
                case (6, 0): m.scale = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .pixels(surface: m.surface, sequence: m.sequence, slot: m.slot,
                           width: m.width, height: m.height, scale: m.scale)
        case 10:
            var m = RootPixelsFields()
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): m.surface = try reader.readUInt32(wire: f.wire)
                case (2, 0): m.sequence = try reader.readUInt32(wire: f.wire)
                case (3, 0): m.slot = try reader.readUInt32(wire: f.wire)
                case (4, 0): m.width = try reader.readUInt32(wire: f.wire)
                case (5, 0): m.height = try reader.readUInt32(wire: f.wire)
                case (6, 0): m.scale = try reader.readUInt32(wire: f.wire)
                case (7, 0): m.x = try reader.readSInt32(wire: f.wire)
                case (8, 0): m.y = try reader.readSInt32(wire: f.wire)
                case (9, 0): m.contentWidth = try reader.readUInt32(wire: f.wire)
                case (10, 0): m.contentHeight = try reader.readUInt32(wire: f.wire)
                case (11, 0): m.configureGeneration = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .rootPixels(surface: m.surface, sequence: m.sequence, slot: m.slot,
                               width: m.width, height: m.height, scale: m.scale,
                               x: m.x, y: m.y, contentWidth: m.contentWidth,
                               contentHeight: m.contentHeight, configureGeneration: m.configureGeneration)
        case 12:
            var width: UInt32 = 0, height: UInt32 = 0, scale: UInt32 = 0
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): width = try reader.readUInt32(wire: f.wire)
                case (2, 0): height = try reader.readUInt32(wire: f.wire)
                case (3, 0): scale = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .capacity(width: width, height: height, scale: scale)
        case 17:
            while let f = try reader.nextField() { try reader.skip(wire: f.wire) }
            return .done
        case 39:
            var reason: UInt32 = 0
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): reason = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .error(reason: reason)
        case 42:
            var surface: UInt32 = 0
            var text = Data()
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): surface = try reader.readUInt32(wire: f.wire)
                case (2, 2): text = try reader.readBytes(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .clipboardExport(surface: surface, text: text)
        case 43:
            var surface: UInt32 = 0, minW: UInt32 = 0, minH: UInt32 = 0, maxW: UInt32 = 0, maxH: UInt32 = 0
            while let f = try reader.nextField() {
                switch (f.number, f.wire) {
                case (1, 0): surface = try reader.readUInt32(wire: f.wire)
                case (2, 0): minW = try reader.readUInt32(wire: f.wire)
                case (3, 0): minH = try reader.readUInt32(wire: f.wire)
                case (4, 0): maxW = try reader.readUInt32(wire: f.wire)
                case (5, 0): maxH = try reader.readUInt32(wire: f.wire)
                default: try reader.skip(wire: f.wire)
                }
            }
            return .sizeLimits(surface: surface, minWidth: minW, minHeight: minH, maxWidth: maxW, maxHeight: maxH)
        default:
            while let f = try reader.nextField() { try reader.skip(wire: f.wire) }
            return .unknown(field: field)
        }
    }
}

private struct PopupPlacementFields {
    var surface: UInt32 = 0, parent: UInt32 = 0, width: UInt32 = 0, height: UInt32 = 0
    var x: Int32 = 0, y: Int32 = 0
}

private struct PopupOffsetFields {
    var surface: UInt32 = 0, parent: UInt32 = 0
    var x: Int32 = 0, y: Int32 = 0, deltaX: Int32 = 0, deltaY: Int32 = 0
}

private struct PixelsFields {
    var surface: UInt32 = 0, sequence: UInt32 = 0, slot: UInt32 = 0
    var width: UInt32 = 0, height: UInt32 = 0, scale: UInt32 = 0
}

private struct RootPixelsFields {
    var surface: UInt32 = 0, sequence: UInt32 = 0, slot: UInt32 = 0
    var width: UInt32 = 0, height: UInt32 = 0, scale: UInt32 = 0
    var x: Int32 = 0, y: Int32 = 0
    var contentWidth: UInt32 = 0, contentHeight: UInt32 = 0, configureGeneration: UInt32 = 0
}
