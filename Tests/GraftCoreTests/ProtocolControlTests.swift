import XCTest
import Darwin
@testable import GraftCore

final class ProtocolControlTests: XCTestCase {
    private let s: UInt32 = 131073
    private let t: UInt32 = 131074
    private let text = Data("猫".utf8)
    private let hello = "0000000f0a0d08021002180220012880103002"
    private let ready = "0000000f120d08021002180220012880083002"
    private let fault = "000000071802ba02020802"
    private let exported = "0000000e1802d20209088180081203e78cab"

    private func bytes(_ hex: String) -> Data {
        var data = Data()
        var rest = hex[...]
        while !rest.isEmpty {
            data.append(UInt8(rest.prefix(2), radix: 16)!)
            rest = rest.dropFirst(2)
        }
        return data
    }

    // Generated with docs/sclereid/m2/session/{host,session_pb2}.py:
    // r = pb.Session(generation=2); m = getattr(r, kind); m.SetInParent()
    // for f,x in zip(m.DESCRIPTOR.fields, values, strict=True): setattr(m,f.name,x)
    // host.frame(r,1024).hex()   # generation=0 for Hello/Ready
    func testPythonHostFrames() throws {
        let h = try SclereidWireDecode.decodeHello(from: bytes(hello).dropFirst(4))
        XCTAssertEqual(h, SclereidHello(major: 2, generation: 2, requiredCapabilities: 2,
                                        format: 1, maxMessageBytes: 2048, lane: 2))
        let reply = SclereidWire.encodeReady(generation: 2, limit: min(h.maxMessageBytes, 1024))
        XCTAssertEqual(try SclereidWire.framed(reply, limit: 1024), bytes(ready))
        let fixtures: [(SclereidHostCommand, String)] = [
            (.stop, "000000051802920100"),
            (.surfaceAck(surface: s, sequence: 7), "0000000b18029a0106088180081007"),
            (.workArea(surface: s, x: -9, y: 0, width: 1200, height: 900), "000000111802ca010c08818008101120b009288407"),
            (.motion(surface: s, x: -1, y: 4), "0000000d1802d201080881800810011808"),
            (.focus(surface: s), "000000091802da010408818008"),
            (.blur(surface: s), "000000091802e2010408818008"),
            (.key(surface: s, code: 30, down: false), "0000000b1802ea010608818008101e"),
            (.leftButton(surface: s, down: true, pressID: 200), "0000000e1802fa010908818008100118c801"),
            (.pointerButton(surface: s, code: 274, down: false), "0000000c180282020708818008109202"),
            (.rightDown(surface: s, x: 0, y: 8), "0000000b18028a0206088180081810"),
            (.rightUp(surface: s, x: -2, y: 5), "0000000d1802920208088180081003180a"),
            (.scroll(surface: s, dx120: -120, dy120: 240), "0000000f1802a2020a0881800810ef0118e003"),
            (.resize(surface: s, width: 640, height: 480), "0000000f1802aa020a0881800810800518e003"),
            (.close(surface: s), "000000091802b2020408818008"),
            (.clipboardRead(surface: s), "000000091802c2020408818008"),
            (.clipboardImport(surface: s, text: text), "0000000e1802ca0209088180081203e78cab")
        ]
        for (command, hex) in fixtures {
            let body = try SclereidWire.checkedEncode(command: command, generation: 2)
            XCTAssertEqual(try SclereidWire.framed(body, limit: 128), bytes(hex), "\(command)")
            XCTAssertThrowsError(try SclereidWireDecode.decodeGuestRecord(from: body))
        }
    }

    func testPythonGuestFrames() throws {
        let fixtures: [(SclereidGuestEvent, String)] = [
            (.open(surface: s), "000000081802220408818008"),
            (.closed(surface: s), "0000000818022a0408818008"),
            (.unmap(surface: s), "000000081802320408818008"),
            (.popupPlacement(surface: t, parent: s, x: -2, y: 3, width: 90, height: 20), "0000001418023a10088280081081800818032006285a3014"),
            (.pixels(surface: t, sequence: 1, slot: 0, width: 90, height: 20, scale: 1), "0000001018024a0c088280081001205a28143001"),
            (.rootPixels(surface: s, sequence: 7, slot: 2, width: 640, height: 480, scale: 2,
                         x: 3, y: 4, contentWidth: 300, contentHeight: 200, configureGeneration: 6),
             "000000201802521c088180081007180220800528e00330023806400848ac0250c8015806"),
            (.move(surface: s, pressID: 200), "0000000b18025a070881800810c801"),
            (.capacity(width: 896, height: 720, scale: 2), "0000000c1802620808800710d0051802"),
            (.sizeLimits(surface: s, minWidth: 1, minHeight: 2, maxWidth: 0, maxHeight: 400), "000000101802da020b0881800810011802289003"),
            (.clipboardExport(surface: s, text: text), exported),
            (.done, "0000000518028a0100")
        ]
        for (event, hex) in fixtures {
            let body = bytes(hex).dropFirst(4)
            XCTAssertEqual(try SclereidWire.framed(body, limit: 128), bytes(hex))
            XCTAssertEqual(try SclereidWireDecode.decodeGuestRecord(from: body, generation: 2)?.event, event)
        }
        let error = bytes(fault).dropFirst(4)
        XCTAssertNil(try SclereidWireDecode.decodeGuestRecord(from: error, generation: 3))
        XCTAssertThrowsError(try SclereidWireDecode.decodeGuestRecord(from: error, generation: 2)) {
            guard case SclereidProtocolError.guestError(2) = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try SclereidWireDecode.decodeGuestRecord(from: error, generation: 1)) {
            guard case SclereidProtocolError.malformed = $0 else { return XCTFail("\($0)") }
        }
    }

    func testStrictWireBounds() throws {
        let valid = Data(bytes(hello).dropFirst(4))
        for i in [3, 5, 7, 9, 12, 14] {
            var bad = valid
            bad[i] = 0
            XCTAssertThrowsError(try SclereidWireDecode.decodeHello(from: bad))
        }
        for body in [valid + valid, valid + bytes("1802"), valid + bytes("8a0100"),
                     bytes("0a0c0802100218022001287f3002"), bytes(ready).dropFirst(4)] {
            XCTAssertThrowsError(try SclereidWireDecode.decodeHello(from: body))
        }
        for hex in ["", "1802", "8a0100", "18008a0100", "18038a0100", "180218028a0100",
                    "18028a01008a0100", "18024200", "18026a00", "1802ea0300", "18022200",
                    "1802220408808008", "1802220408818004", "180222080881800808818008",
                    "180222020a00", "18022206088180808010", "1882808080108a0100", "18028a01ff",
                    "18023a0c088280081081800428013001", "18025a0408818008", "1802ba02020805",
                    "18024a0e0882800810011808205a28143001", "1802620808800710d0051803",
                    "1802521c088180081007180220800528e00330023806400848ff0250c8015806",
                    "1802d20207088180081201ff", "1802d2020708818008120100"] {
            XCTAssertThrowsError(try SclereidWireDecode.decodeGuestRecord(from: bytes(hex), generation: 2), hex)
        }
        XCTAssertThrowsError(try SclereidWire.framed(Data(), limit: 128))
        XCTAssertThrowsError(try SclereidWire.framed(Data(count: 129), limit: 128))
        XCTAssertThrowsError(try SclereidWire.framed(Data(count: 1025), limit: 2048))
    }

    func testCommandBounds() throws {
        let invalid: [SclereidHostCommand] = [
            .close(surface: 65537), .focus(surface: 131072), .surfaceAck(surface: s, sequence: 0),
            .key(surface: s, code: 768, down: true), .pointerButton(surface: s, code: 288, down: false),
            .resize(surface: s, width: 1, height: 0), .workArea(surface: s, x: 0, y: 0, width: .max, height: 1),
            .clipboardImport(surface: s, text: Data([0])), .clipboardImport(surface: s, text: Data([255])),
            .clipboardImport(surface: s, text: Data(repeating: 65, count: 97))
        ]
        for command in invalid {
            XCTAssertThrowsError(try SclereidWire.checkedEncode(command: command, generation: 2))
        }
        let maxText = Data(String(repeating: "猫", count: 32).utf8)
        let body = try SclereidWire.checkedEncode(command: .clipboardImport(surface: .max, text: maxText), generation: 65535)
        XCTAssertNoThrow(try SclereidWire.framed(body, limit: 128))
        XCTAssertThrowsError(try SclereidWire.checkedEncode(command: .stop, generation: 65536))
    }
}

extension ProtocolControlTests {
    private func withSession(clipboard: Bool, test: (SclereidSession, FileHandle) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
        let region = dir.appendingPathComponent(UUID().uuidString)
        try Data().write(to: region)
        defer { try? FileManager.default.removeItem(at: region) }
        let file = try FileHandle(forWritingTo: region)
        try file.truncate(atOffset: UInt64(SclereidConstants.daxRegionBytes))
        try file.close()
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return XCTFail("socket") }
        defer { close(listener) }
        let path = dir.appendingPathComponent(String(UUID().uuidString.prefix(3))).path
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8CString.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw XCTSkip("temporary path exceeds sockaddr_un")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8CString.map { UInt8(bitPattern: $0) }) }
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { return XCTFail("bind: \(errno)") }
        defer { unlink(path) }
        guard listen(listener, 1) == 0 else { return XCTFail("listen") }
        let session = try SclereidSession(framePortPath: path, regionURL: region, generation: 2,
                                         lane: .keyboard, privateClipboard: clipboard)
        defer { session.stop() }
        try session.connect(timeout: 1)
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return XCTFail("accept") }
        let peer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        XCTAssertEqual(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)), 0)
        XCTAssertThrowsError(try session.send(.stop))
        session.startHandshake()
        for b in bytes(hello) { try peer.write(contentsOf: Data([b])) }
        try session.waitForHandshake(timeout: 2)
        XCTAssertEqual(peer.readData(ofLength: 19), bytes(ready))
        try test(session, peer)
    }

    func testPrivateSessionAndTerminalError() throws {
        try withSession(clipboard: true) { session, peer in
            let received = expectation(description: "private export")
            let disconnected = expectation(description: "guest fault")
            session.onEvent = { [s, text] event in
                XCTAssertEqual(event, .clipboardExport(surface: s, text: text))
                received.fulfill()
            }
            session.onDisconnect = { error in
                if case SclereidProtocolError.guestError(2)? = error {} else { XCTFail("unexpected error") }
                disconnected.fulfill()
            }
            try session.send(.clipboardImport(surface: s, text: text))
            try session.send(.clipboardRead(surface: s))
            XCTAssertEqual(peer.readData(ofLength: 31), bytes("0000000e1802ca0209088180081203e78cab000000091802c2020408818008"))
            try peer.write(contentsOf: bytes("000000071801ba02020802" + exported + fault))
            wait(for: [received, disconnected], timeout: 3, enforceOrder: true)
            XCTAssertThrowsError(try session.send(.stop))
        }
    }

    func testRejectUnsolicitedClipboard() throws {
        try withSession(clipboard: true) { session, peer in
            let disconnected = expectation(description: "unsolicited export")
            session.onEvent = { _ in XCTFail("unsolicited clipboard event") }
            session.onDisconnect = { error in
                XCTAssertNotNil(error)
                disconnected.fulfill()
            }
            try peer.write(contentsOf: bytes(exported))
            wait(for: [disconnected], timeout: 3)
        }
    }

    func testDefaultClipboardAndTruncation() throws {
        try withSession(clipboard: false) { session, peer in
            XCTAssertThrowsError(try session.send(.clipboardRead(surface: s)))
            XCTAssertThrowsError(try session.send(.clipboardImport(surface: s, text: text)))
            let disconnected = expectation(description: "partial frame")
            session.onDisconnect = { error in
                if case SclereidProtocolError.malformed(_)? = error {} else { XCTFail("expected truncation") }
                disconnected.fulfill()
            }
            try peer.write(contentsOf: bytes("000000071802"))
            shutdown(peer.fileDescriptor, SHUT_WR)
            wait(for: [disconnected], timeout: 3)
        }
    }
}
