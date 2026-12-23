import AppKit
import XCTest
@testable import GraftCore

final class WindowControlTests: XCTestCase {
    private let id: UInt32 = 65537

    func testPhysicalKeysScrollAndWorkArea() {
        XCTAssertEqual(WindowInput.codes[0x0a], 86) // ISO
        XCTAssertEqual(WindowInput.codes[0x5d], 124) // JIS
        XCTAssertEqual(WindowInput.codes[0x4c], 96) // keypad enter
        XCTAssertEqual(WindowInput.codes[0x5a], 190) // F20
        XCTAssertNil(WindowInput.codes[0xff])
        XCTAssertEqual(WindowInput.scrollAxis(0, precise: true), 0)
        XCTAssertEqual(WindowInput.scrollAxis(-0.25, precise: true), 30)
        XCTAssertEqual(WindowInput.scrollAxis(2, precise: false), -2400)
        XCTAssertEqual(WindowInput.scrollAxis(.nan, precise: true), 0)
        XCTAssertEqual(WindowInput.scrollAxis(.greatestFiniteMagnitude, precise: true), .min)
        let area = WindowInput.workArea(surface: id, visible: NSRect(x: -100, y: 20, width: 800, height: 600),
                                        content: NSRect(x: 10.5, y: 200.5, width: 160, height: 100))
        XCTAssertEqual(area, .workArea(surface: id, x: -110, y: -319, width: 799, height: 599))
    }

    func testMoveRequiresCurrentKeyPressAndCatchesUp() {
        var press = WindowPress(id: 17, start: NSPoint(x: 50, y: 45), origin: NSPoint(x: -20, y: 200),
                                latest: NSPoint(x: 51, y: 30))
        press.begin(16, isKey: true)
        press.begin(17, isKey: false)
        XCTAssertNil(press.destination)
        press.begin(17, isKey: true)
        XCTAssertEqual(press.destination, NSPoint(x: -19, y: 185))
        press.latest = NSPoint(x: 75, y: 45)
        XCTAssertEqual(press.destination, NSPoint(x: 5, y: 200))
    }

    @MainActor
    private func host(privateClipboard: Bool = false, write: @escaping (SclereidHostCommand) throws -> Void) throws -> SclereidWindowHost {
        _ = NSApplication.shared
        let dir = ProcessInfo.processInfo.environment["COMMANDCODE_SCRATCHPAD"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(SclereidConstants.daxRegionBytes))
        try file.close()
        let session = try SclereidSession(framePortPath: "", regionURL: url, generation: 1, lane: .keyboard,
                                          privateClipboard: privateClipboard)
        return SclereidWindowHost(session: session, appName: "WindowControlTests", write: write)
    }

    private func root(_ sequence: UInt32, scale: UInt32 = 1, width: UInt32 = 200,
                      generation: UInt32 = 0) -> SclereidGuestEvent {
        .rootPixels(surface: id, sequence: sequence, slot: 0, width: (width + 8) * scale,
                    height: 128 * scale, scale: scale, x: 4, y: 4, contentWidth: width,
                    contentHeight: 120, configureGeneration: generation)
    }

    @MainActor
    func testOpenLimitsRetinaUnmapRemapAndClose() throws {
        var commands: [SclereidHostCommand] = [], counts: [Int] = []
        var empty = 0
        let host = try host { commands.append($0) }
        defer { host.closeAll() }
        host.onSurfaceCountChanged = { counts.append($0) }
        host.onAllSurfacesClosed = { empty += 1 }
        host.onFailure = { XCTFail("\($0)") }
        host.handle(.capacity(width: 896, height: 720, scale: 2))
        host.handle(.open(surface: id))
        host.handle(.sizeLimits(surface: id, minWidth: 150, minHeight: 90, maxWidth: 300, maxHeight: 0))
        host.handle(root(1))
        XCTAssertNil(host.windowForSurface(id))
        XCTAssertEqual(commands, [.surfaceAck(surface: id, sequence: 1)])
        host.handle(root(2, scale: 2))
        let window = try XCTUnwrap(host.windowForSurface(id))
        XCTAssertEqual(window.contentMinSize, NSSize(width: 150, height: 90))
        XCTAssertEqual(window.contentMaxSize, NSSize(width: 300, height: 352))
        XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 200, height: 120))
        window.performClose(nil)
        XCTAssertEqual(commands.last, .close(surface: id))
        XCTAssertTrue(host.windowForSurface(id) === window)
        host.handle(.unmap(surface: id))
        XCTAssertNil(host.windowForSurface(id))
        XCTAssertEqual(empty, 0)
        host.handle(root(3, scale: 2))
        XCTAssertEqual(host.windowForSurface(id)?.contentMaxSize.width, 440)
        XCTAssertEqual(commands.last, .surfaceAck(surface: id, sequence: 3))
        host.handle(.closed(surface: id))
        host.closeAll()
        XCTAssertEqual(counts, [1, 0])
        XCTAssertEqual(empty, 1)
    }

    @MainActor
    func testPopupKeyboardModifiersButtonsAndBranchCleanup() throws {
        var commands: [SclereidHostCommand] = []
        let host = try host { commands.append($0) }
        defer { host.closeAll() }
        host.onFailure = { XCTFail("\($0)") }
        host.handle(.open(surface: id))
        host.handle(root(1))
        for i: UInt32 in 1...2 {
            host.handle(.popupPlacement(surface: id + i, parent: id + i - 1, x: -4, y: 10, width: 40, height: 30))
            XCTAssertNil(host.windowForSurface(id + i))
            host.handle(.pixels(surface: id + i, sequence: 1, slot: i, width: 40, height: 30, scale: 1))
            let child = try XCTUnwrap(host.windowForSurface(id + i))
            XCTAssertTrue(child.parent === host.windowForSurface(id + i - 1))
            XCTAssertFalse(child.canBecomeKey)
        }
        let target = id + 2
        commands.removeAll()
        host.flagsChanged(surface: id, key: 56, flags: [.shift, .init(rawValue: 2)])
        host.flagsChanged(surface: id, key: 60, flags: [.shift, .init(rawValue: 6)])
        host.flagsChanged(surface: id, key: 56, flags: [.shift, .init(rawValue: 4)])
        host.flagsChanged(surface: id, key: 56, flags: [.shift, .init(rawValue: 4)])
        host.blur(surface: id)
        XCTAssertEqual(commands, [.key(surface: target, code: 42, down: true), .key(surface: target, code: 54, down: true),
                                  .key(surface: target, code: 42, down: false), .blur(surface: target)])
        commands.removeAll()
        host.mouseDown(surface: target, x: 1, y: 2, point: .zero)
        host.mouseUp(surface: target, x: -1, y: 55)
        host.otherMouseDown(surface: target, button: 8, x: 1, y: 2)
        host.scroll(surface: target, x: 1, y: 2, dx: 0, dy: 0, precise: false)
        host.scroll(surface: target, x: 1, y: 2, dx: 0, dy: 1, precise: true)
        XCTAssertEqual(commands, [.motion(surface: target, x: 1, y: 2), .leftButton(surface: target, down: true, pressID: 0),
                                  .leftButton(surface: target, down: false, pressID: 0), .motion(surface: target, x: 1, y: 2),
                                  .scroll(surface: target, dx120: 0, dy120: -120)])
        host.handle(.closed(surface: id + 1))
        XCTAssertNil(host.windowForSurface(target))
        host.key(surface: id, code: 30, down: true)
        XCTAssertEqual(commands.last, .key(surface: id, code: 30, down: true))
    }

    @MainActor
    func testResizeCoalescesAndStaleFrameCannotUndoDrag() async throws {
        var commands: [SclereidHostCommand] = []
        let host = try host { commands.append($0) }
        defer { host.closeAll() }
        host.onFailure = { XCTFail("\($0)") }
        host.handle(.open(surface: id))
        host.handle(root(1))
        let window = try XCTUnwrap(host.windowForSurface(id))
        let view = try XCTUnwrap(window.contentView as? SclereidInputView)
        window.setContentSize(NSSize(width: 210, height: 120))
        window.setContentSize(NSSize(width: 230, height: 120))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(commands.filter { if case .resize = $0 { return true }; return false },
                       [.resize(surface: id, width: 230, height: 120)])
        host.handle(root(2, width: 210))
        XCTAssertEqual(commands.last, .surfaceAck(surface: id, sequence: 2))
        XCTAssertEqual(view.bounds.width, 230)
        XCTAssertEqual(view.image?.width, 200)
        host.handle(root(3, width: 230, generation: 1))
        XCTAssertEqual(view.image?.width, 230)
        XCTAssertTrue(view === window.contentView)
    }

    @MainActor
    func testCopyFailureHasNoAck() throws {
        var commands: [SclereidHostCommand] = []
        let host = try host { commands.append($0) }
        var failure: Error?
        host.onFailure = { failure = $0 }
        host.handle(.open(surface: id))
        host.session.stop()
        host.handle(root(1))
        XCTAssertNotNil(failure)
        XCTAssertTrue(commands.isEmpty)
    }

    @MainActor
    func testExportRequiresOptInAndDoneIsTerminal() throws {
        let data = Data("private".utf8)
        for enabled in [false, true] {
            let host = try host(privateClipboard: enabled) { _ in XCTFail("unexpected command") }
            var failures = 0, completions = 0
            var exported: Data?
            host.onFailure = { _ in failures += 1 }
            host.onDone = { completions += 1 }
            host.onClipboardExport = { surface, bytes in
                XCTAssertEqual(surface, self.id)
                exported = bytes
            }
            host.handle(.clipboardExport(surface: id, text: data))
            host.handle(.done)
            host.handle(.done)
            XCTAssertEqual(exported, enabled ? data : nil)
            XCTAssertEqual(failures, enabled ? 0 : 1)
            XCTAssertEqual(completions, enabled ? 1 : 0)
        }
    }

    @MainActor
    func testRootPressReleaseBlurAndPointerCommands() throws {
        var commands: [SclereidHostCommand] = []
        let host = try host { commands.append($0) }
        defer { host.closeAll() }
        host.handle(.open(surface: id))
        host.handle(root(1))
        let window = try XCTUnwrap(host.windowForSurface(id))
        commands.removeAll()
        let origin = window.frame.origin
        host.mouseDown(surface: id, x: 10, y: 20, point: .zero)
        let delta = NSPoint(x: 5, y: -5)
        XCTAssertFalse(host.drag(surface: id, point: delta))
        host.handle(.move(surface: id, pressID: 2))
        XCTAssertEqual(window.frame.origin, origin)
        host.mouseUp(surface: id, x: -100, y: 0)
        host.handle(.move(surface: id, pressID: 1))
        XCTAssertFalse(host.drag(surface: id, point: delta))
        host.mouseDown(surface: id, x: 10, y: 20, point: .zero)
        host.blur(surface: id)
        host.handle(.move(surface: id, pressID: 2))
        XCTAssertFalse(host.drag(surface: id, point: delta))
        host.rightMouseDown(surface: id, x: 5, y: 7)
        host.rightMouseUp(surface: id, x: -1, y: 7)
        host.otherMouseDown(surface: id, button: 7, x: 5, y: 7)
        host.otherMouseUp(surface: id, button: 7, x: 5, y: 7)
        XCTAssertEqual(commands, [
            .motion(surface: id, x: 10, y: 20), .leftButton(surface: id, down: true, pressID: 1),
            .leftButton(surface: id, down: false, pressID: 0), .motion(surface: id, x: 10, y: 20),
            .leftButton(surface: id, down: true, pressID: 2), .blur(surface: id),
            .rightDown(surface: id, x: 5, y: 7), .rightUp(surface: id, x: -1, y: 7),
            .motion(surface: id, x: 5, y: 7), .pointerButton(surface: id, code: 279, down: true),
            .pointerButton(surface: id, code: 279, down: false)
        ])
    }

    @MainActor
    func testInvalidFrameAndFailedAckAreTerminal() throws {
        enum Fault: Error { case ack }
        for invalid in [true, false] {
            var errors: [Error] = [], attempts = 0
            let host = try host { command in
                if case .surfaceAck = command { attempts += 1; throw Fault.ack }
            }
            host.onFailure = { errors.append($0) }
            host.handle(.open(surface: id))
            host.handle(.capacity(width: 896, height: 720, scale: 2))
            host.handle(root(invalid ? 2 : 1))
            host.handle(root(1))
            XCTAssertEqual(errors.count, 1)
            XCTAssertEqual(errors.first is Fault, !invalid)
            XCTAssertEqual(attempts, invalid ? 0 : 1)
        }
    }
}
