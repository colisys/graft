import AppKit
import QuartzCore

private func makeCGImage(from frame: SclereidFrameImage) -> CGImage? {
    let format = CGBitmapInfo.byteOrder32Little.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
    )
    guard let provider = CGDataProvider(data: frame.data as CFData),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else {
        return nil
    }
    return CGImage(
        width: frame.pixelWidth,
        height: frame.pixelHeight,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: frame.pixelWidth * 4,
        space: space,
        bitmapInfo: format,
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )
}

enum WindowInput {
    // AppKit virtual key position -> Linux evdev, independent of layout/text.
    // Unlisted codes pass to AppKit. This does not see system shortcuts eaten by
    // macOS, consumer/media keys delivered as systemDefined, or raw HID usages.
    static let codes: [UInt16: UInt32] = [
        // ANSI letters, digits and punctuation, plus ISO Section (0x0a).
        0x00:30, 0x01:31, 0x02:32, 0x03:33, 0x04:35, 0x05:34, 0x06:44, 0x07:45,
        0x08:46, 0x09:47, 0x0a:86, 0x0b:48, 0x0c:16, 0x0d:17, 0x0e:18, 0x0f:19,
        0x10:21, 0x11:20, 0x12:2, 0x13:3, 0x14:4, 0x15:5, 0x16:7, 0x17:6,
        0x18:13, 0x19:10, 0x1a:8, 0x1b:12, 0x1c:9, 0x1d:11, 0x1e:27, 0x1f:24,
        0x20:22, 0x21:26, 0x22:23, 0x23:25, 0x25:38, 0x26:36, 0x27:40, 0x28:37,
        0x29:39, 0x2a:43, 0x2b:51, 0x2c:53, 0x2d:49, 0x2e:50, 0x2f:52, 0x32:41,
        // Editing, navigation, arrows. Apple Help shares the PC Insert position.
        0x24:28, 0x30:15, 0x31:57, 0x33:14, 0x35:1, 0x6e:127, 0x72:110,
        0x73:102, 0x74:104, 0x75:111, 0x77:107, 0x79:109, 0x7b:105, 0x7c:106, 0x7d:108, 0x7e:103,
        // Keypad (Clear maps to NumLock); JIS Yen, Ro, keypad comma, Eisu, Kana.
        0x41:83, 0x43:55, 0x45:78, 0x47:69, 0x4b:98, 0x4c:96, 0x4e:74, 0x51:117,
        0x52:82, 0x53:79, 0x54:80, 0x55:81, 0x56:75, 0x57:76, 0x58:77, 0x59:71, 0x5b:72, 0x5c:73,
        0x5d:124, 0x5e:89, 0x5f:95, 0x66:94, 0x68:93,
        // F1–F20, plus volume keys if delivered as ordinary key events.
        0x7a:59, 0x78:60, 0x63:61, 0x76:62, 0x60:63, 0x61:64, 0x62:65, 0x64:66,
        0x65:67, 0x6d:68, 0x67:87, 0x6f:88, 0x69:183, 0x6b:184, 0x71:185, 0x6a:186,
        0x40:187, 0x4f:188, 0x50:189, 0x5a:190, 0x48:115, 0x49:114, 0x4a:113
    ]
    // Low side bits are NX_DEVICE*KEYMASK (IOKit hidsystem/IOLLEvent.h).
    static let modifiers: [UInt16: (code: UInt32, flag: NSEvent.ModifierFlags, side: UInt)] = [
        0x36:(126, .command, 0x10), 0x37:(125, .command, 0x08),
        0x38:(42, .shift, 0x02), 0x3c:(54, .shift, 0x04),
        0x3a:(56, .option, 0x20), 0x3d:(100, .option, 0x40),
        0x3b:(29, .control, 0x01), 0x3e:(97, .control, 0x2000),
        0x39:(58, .capsLock, 0), 0x3f:(464, .function, 0)
    ]

    static func scrollAxis(_ delta: CGFloat, precise: Bool) -> Int32 {
        guard delta.isFinite else { return 0 }
        let value = (-delta * (precise ? 120 : 1200)).rounded()
        return Int32(min(CGFloat(Int32.max), max(CGFloat(Int32.min), value)))
    }

    static func workArea(surface: UInt32, visible: NSRect, content: NSRect) -> SclereidHostCommand? {
        let x = ceil(visible.minX - content.minX), y = ceil(content.maxY - visible.maxY)
        let width = floor(visible.maxX - content.minX) - x
        let height = floor(content.maxY - visible.minY) - y
        guard width > 0, height > 0 else { return nil }
        return .workArea(surface: surface, x: Int32(x), y: Int32(y), width: UInt32(width), height: UInt32(height))
    }
}

struct WindowPress {
    let id: UInt32
    let start: NSPoint
    let origin: NSPoint
    var latest: NSPoint
    private(set) var moving = false

    mutating func begin(_ pressID: UInt32, isKey: Bool) {
        if isKey && id == pressID && id != 0 { moving = true }
    }

    var destination: NSPoint? {
        guard moving else { return nil }
        return NSPoint(x: origin.x + latest.x - start.x, y: origin.y + latest.y - start.y)
    }
}

final class SclereidInputView: NSView {
    weak var host: SclereidWindowHost?
    var surface: UInt32 = 0
    var imageSize: NSSize?
    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { window is SclereidRootWindow }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        // Do not stretch a stale frame while a native resize is outstanding.
        let size = imageSize ?? bounds.size
        context.clear(bounds)
        context.draw(image, in: NSRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height))
    }

    private func guestPoint(for event: NSEvent) -> (Int32, Int32) {
        let point = convert(event.locationInWindow, from: nil)
        let x = Int(floor(point.x))
        let y = Int(floor(bounds.height - point.y))
        return (Int32(clamping: x), Int32(clamping: y))
    }

    override func mouseMoved(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.motion(surface: surface, x: x, y: y)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        if host?.drag(surface: surface, point: point) != true { mouseMoved(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        guard let window else { return }
        host?.mouseDown(surface: surface, x: x, y: y, point: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseUp(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.mouseUp(surface: surface, x: x, y: y)
    }

    override func rightMouseDown(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.rightMouseDown(surface: surface, x: x, y: y)
    }

    override func rightMouseUp(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.rightMouseUp(surface: surface, x: x, y: y)
    }

    override func otherMouseDown(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.otherMouseDown(surface: surface, button: Int32(event.buttonNumber), x: x, y: y)
    }

    override func otherMouseUp(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.otherMouseUp(surface: surface, button: Int32(event.buttonNumber), x: x, y: y)
    }

    override func scrollWheel(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.scroll(surface: surface, x: x, y: y, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                     precise: event.hasPreciseScrollingDeltas)
    }

    override func keyDown(with event: NSEvent) {
        guard let code = WindowInput.codes[event.keyCode] else { super.keyDown(with: event); return }
        if event.isARepeat { return }
        host?.key(surface: surface, code: code, down: true)
    }

    override func keyUp(with event: NSEvent) {
        guard let code = WindowInput.codes[event.keyCode] else { super.keyUp(with: event); return }
        host?.key(surface: surface, code: code, down: false)
    }

    override func flagsChanged(with event: NSEvent) {
        guard WindowInput.modifiers[event.keyCode] != nil else { super.flagsChanged(with: event); return }
        host?.flagsChanged(surface: surface, key: event.keyCode, flags: event.modifierFlags)
    }
}

private final class SclereidRootWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func bounded(_ size: NSSize) -> NSSize {
        NSSize(width: min(contentMaxSize.width, max(contentMinSize.width, size.width.rounded())),
               height: min(contentMaxSize.height, max(contentMinSize.height, size.height.rounded())))
    }
    var restoreFrame: NSRect?
    private var zooming = false

    func noteResize() {
        if !zooming { restoreFrame = nil }
    }

    override func zoom(_ sender: Any?) {
        guard let area = screen?.visibleFrame else { return }
        zooming = true
        defer { zooming = false }
        if let original = restoreFrame {
            restoreFrame = nil
            let content = contentRect(forFrameRect: original)
            var target = frameRect(forContentRect: NSRect(origin: content.origin, size: bounded(content.size)))
            target.origin.y = original.maxY - target.height
            setFrame(target, display: true)
        } else {
            let available = contentRect(forFrameRect: area).size
            let size = bounded(NSSize(width: floor(available.width), height: floor(available.height)))
            var target = frameRect(forContentRect: NSRect(origin: .zero, size: size))
            target.origin = NSPoint(x: area.minX, y: area.maxY - target.height)
            restoreFrame = frame
            setFrame(target, display: true)
        }
    }
}

private final class SclereidPopupWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class RootWindowState: NSObject, NSWindowDelegate {
    let surface: UInt32
    let window: SclereidRootWindow
    let view: SclereidInputView
    weak var host: SclereidWindowHost?

    var knownSize: NSSize?
    var pendingSize: NSSize?
    var resizeGeneration: UInt32 = 0
    var resizeTick = false
    var applyingFrame = false
    var workArea: SclereidHostCommand?
    var press: WindowPress?
    var heldModifiers: Set<UInt16> = []
    var margin = NSSize.zero
    var mismatch: (size: NSSize, since: TimeInterval)?

    init(surface: UInt32, title: String, size: NSSize, host: SclereidWindowHost) {
        self.surface = surface
        self.host = host
        let view = SclereidInputView(frame: NSRect(origin: .zero, size: size))
        view.surface = surface
        view.host = host
        let window = SclereidRootWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.collectionBehavior.insert(.fullScreenNone)
        window.isMovableByWindowBackground = false
        window.isOpaque = false
        window.backgroundColor = .clear
        knownSize = size
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.tabbingMode = .disallowed
        window.acceptsMouseMovedEvents = true
        window.contentMinSize = NSSize(width: 1, height: 1)
        window.contentView = view
        self.window = window
        self.view = view
        super.init()
        window.delegate = self
    }

    func applyLimits(capacity: NSSize, capacityScale: Int, appMin: NSSize, appMax: NSSize) {
        let cap = NSSize(width: floor(capacity.width / CGFloat(capacityScale)) - margin.width,
                         height: floor(capacity.height / CGFloat(capacityScale)) - margin.height)
        let high = NSSize(
            width: max(1, min(cap.width, appMax.width > 0 ? appMax.width : cap.width)),
            height: max(1, min(cap.height, appMax.height > 0 ? appMax.height : cap.height))
        )
        let low = NSSize(
            width: min(high.width, max(1, appMin.width)),
            height: min(high.height, max(1, appMin.height))
        )
        if window.contentMaxSize != high { window.contentMaxSize = high }
        if window.contentMinSize != low { window.contentMinSize = low }
    }

    func windowWillResize(_ sender: NSWindow, to proposed: NSSize) -> NSSize {
        let content = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: proposed))
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: window.bounded(content.size))).size
    }

    func enforceBounds() {
        let size = window.bounded(view.bounds.size)
        if size != view.bounds.size { applyContentSize(size) }
        queueResize(size)
    }

    func applyContentSize(_ size: NSSize) {
        applyingFrame = true
        window.setContentSize(size)
        applyingFrame = false
        host?.geometryChanged(surface)
    }

    func windowDidMove(_ notification: Notification) { host?.geometryChanged(surface) }
    func windowDidChangeScreen(_ notification: Notification) { host?.geometryChanged(surface) }
    func windowDidChangeBackingProperties(_ notification: Notification) { host?.geometryChanged(surface) }
    func windowDidDeminiaturize(_ notification: Notification) {
        window.makeFirstResponder(view)
        host?.geometryChanged(surface)
    }

    func windowDidResize(_ notification: Notification) {
        guard !applyingFrame else { return }
        window.noteResize()
        host?.geometryChanged(surface)
        enforceBounds()
    }

    private func queueResize(_ size: NSSize) {
        guard knownSize != size else { return }
        mismatch = nil
        knownSize = size
        pendingSize = size
        guard !resizeTick else { return }
        resizeTick = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeTick = false
            guard let pending = self.pendingSize else { return }
            self.resizeGeneration &+= 1
            self.host?.resize(surface: self.surface, width: Int(pending.width), height: Int(pending.height))
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The client may decline, so a subsequent native request must be forwarded too.
        host?.close(surface: surface)
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        window.makeFirstResponder(view)
        host?.focus(surface: surface)
    }

    func windowDidResignKey(_ notification: Notification) {
        host?.blur(surface: surface)
    }
}

@MainActor
private final class PopupWindowState {
    let surface: UInt32
    let window: SclereidPopupWindow
    let view: SclereidInputView
    var placement: NSPoint = .zero
    var size: NSSize = .zero
    weak var parentWindow: NSWindow?

    init(surface: UInt32, parentWindow: NSWindow, placement: NSPoint, size: NSSize, host: SclereidWindowHost) {
        self.surface = surface
        self.parentWindow = parentWindow
        self.placement = placement
        self.size = size
        let view = SclereidInputView(frame: NSRect(origin: .zero, size: size))
        view.surface = surface
        view.host = host
        let window = SclereidPopupWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.colorSpace = .sRGB
        window.isOpaque = false
        window.backgroundColor = .clear
        window.acceptsMouseMovedEvents = true
        window.contentView = view
        self.window = window
        self.view = view
        reposition()
        parentWindow.addChildWindow(window, ordered: .above)
        window.orderFront(nil)
    }

    func reposition() {
        guard let parentWindow else { return }
        let content = parentWindow.contentRect(forFrameRect: parentWindow.frame)
        let x = content.minX + placement.x
        let y = content.maxY - placement.y - size.height
        window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    func close() {
        window.parent?.removeChildWindow(window)
        window.contentView = nil
        window.close()
    }
}

@MainActor
public final class SclereidWindowHost: NSObject {
    public let session: SclereidSession
    public let appName: String
    public var onSurfaceCountChanged: ((Int) -> Void)?
    public var onAllSurfacesClosed: (() -> Void)?

    public var onFailure: ((Error) -> Void)?
    public var onDone: (() -> Void)?
    public var onClipboardExport: ((UInt32, Data) -> Void)?

    // OPEN is a role declaration. Only a presented frame owns a native window;
    // UNMAP drops that window but not the role or the bridge's frame counter.
    private struct RootRole {
        var minimum = NSSize.zero
        var maximum = NSSize.zero
        var generation: UInt32 = 0
        var origin: NSPoint?
    }
    private struct Placement {
        let parent: UInt32
        let origin: NSPoint
        let size: NSSize
    }
    private var roles: [UInt32: RootRole] = [:]
    private var roots: [UInt32: RootWindowState] = [:]
    private var placements: [UInt32: Placement] = [:]
    private var popups: [UInt32: PopupWindowState] = [:]
    private var pendingImages: [UInt32: CGImage] = [:]
    private var popupOrder: [UInt32] = []
    private var frames: [UInt32: (sequence: UInt32, slot: UInt32)] = [:]
    private var nextPressID: UInt32 = 1
    private var capacity = NSSize(width: SclereidConstants.maxSurfaceWidth, height: SclereidConstants.maxSurfaceHeight)
    private var capacityScale = 1
    private var lastSurfaceCount = 0
    private var keyUpMonitor: Any?
    private var closed = false
    private var failed = false
    private let write: (SclereidHostCommand) throws -> Void

    public convenience init(session: SclereidSession, appName: String) {
        self.init(session: session, appName: appName, write: session.send)
    }

    init(session: SclereidSession, appName: String, write: @escaping (SclereidHostCommand) throws -> Void) {
        self.session = session
        self.appName = appName
        self.write = write
        super.init()
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, let window = event.window ?? NSApp.keyWindow, window.isKeyWindow,
                  let view = window.firstResponder as? SclereidInputView, view.host === self,
                  WindowInput.codes[event.keyCode] != nil else { return event }
            view.keyUp(with: event)
            return nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit {
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }
    }

    private func fail(_ error: Error) {
        guard !failed, !closed else { return }
        failed = true
        onFailure?(error)
        closeAll()
    }

    private func send(_ command: SclereidHostCommand) {
        guard !closed, !failed else { return }
        do { try write(command) } catch { fail(error) }
    }

    public func handle(_ event: SclereidGuestEvent) {
        guard !closed, !failed else { return }
        do { try receive(event) } catch { fail(error) }
    }

    private func receive(_ event: SclereidGuestEvent) throws {
        switch event {
        case .open(let id):
            guard roles[id] == nil, placements[id] == nil else { throw SclereidProtocolError.malformed("duplicate OPEN") }
            roles[id] = RootRole()
            reportSurfaceCount()
        case .closed(let id), .unmap(let id):
            removeBranch(id)
            if case .closed = event {
                roles[id] = nil
                frames[id] = nil
            }
            reportSurfaceCount()
        case .sizeLimits(let id, let minW, let minH, let maxW, let maxH):
            guard roles[id] != nil else { throw SclereidProtocolError.malformed("limits before OPEN") }
            roles[id]?.minimum = NSSize(width: Int(minW), height: Int(minH))
            roles[id]?.maximum = NSSize(width: Int(maxW), height: Int(maxH))
            if let state = roots[id] { applyLimits(state); state.enforceBounds() }
        case .capacity(let width, let height, let scale):
            guard (1...2).contains(scale), width >= scale, height >= scale,
                  width <= SclereidConstants.maxSurfaceWidth, height <= SclereidConstants.maxSurfaceHeight else {
                throw SclereidProtocolError.malformed("invalid frame capacity")
            }
            capacity = NSSize(width: Int(width), height: Int(height))
            capacityScale = Int(scale)
            for state in roots.values { applyLimits(state); state.enforceBounds() }
        case .popupPlacement(let id, let parent, let x, let y, let width, let height):
            guard roles[id] == nil, placements[id] == nil, roles[parent] != nil || placements[parent] != nil,
                  width > 0, height > 0, CGFloat(width) <= capacity.width, CGFloat(height) <= capacity.height else {
                throw SclereidProtocolError.malformed("invalid popup placement")
            }
            placements[id] = Placement(parent: parent, origin: NSPoint(x: Int(x), y: Int(y)),
                                       size: NSSize(width: Int(width), height: Int(height)))
        case .popupOffset:
            // Legacy POPUP lane uses buffer offsets. KEYBOARD uses popupPlacement exclusively.
            throw SclereidProtocolError.malformed("popupOffset on KEYBOARD lane")
        case .move(let id, let pressID):
            guard let root = roots[id] else { return }
            root.press?.begin(pressID, isKey: root.window.isKeyWindow)
            if root.press?.id == pressID, let destination = root.press?.destination {
                root.window.setFrameOrigin(destination)
            }
        case .pixels(let id, let sequence, let slot, let width, let height, let scale):
            guard let placement = placements[id], CGFloat(width) == placement.size.width * CGFloat(scale),
                  CGFloat(height) == placement.size.height * CGFloat(scale) else {
                throw SclereidProtocolError.malformed("invalid popup frame geometry")
            }
            let image = try copyImage(id, sequence, slot, width, height, scale)
            if Int(scale) == capacityScale {
                pendingImages[id] = image
                presentPopup(id)
            }
            send(.surfaceAck(surface: id, sequence: sequence))
        case .rootPixels(let id, let sequence, let slot, let width, let height, let scale,
                         let x, let y, let contentWidth, let contentHeight, let generation):
            guard let role = roles[id], generation <= (roots[id]?.resizeGeneration ?? role.generation),
                  x >= 0, y >= 0, contentWidth > 0, contentHeight > 0, (1...2).contains(scale),
                  UInt64(x) + UInt64(contentWidth) <= width / scale,
                  UInt64(y) + UInt64(contentHeight) <= height / scale else {
                throw SclereidProtocolError.malformed("invalid root frame geometry or generation")
            }
            let crop = NSRect(x: Int(x), y: Int(y), width: Int(contentWidth), height: Int(contentHeight))
            let image = try copyImage(id, sequence, slot, width, height, scale, crop: crop)
            if Int(scale) == capacityScale {
                let margin = NSSize(width: Int(width / scale - contentWidth), height: Int(height / scale - contentHeight))
                presentRoot(id, role: role, size: crop.size, margin: margin, generation: generation, image: image)
            }
            // Valid stale and initial low-resolution submissions still own their slots.
            send(.surfaceAck(surface: id, sequence: sequence))
        case .clipboardExport(let id, let text):
            guard session.privateClipboard else { throw SclereidProtocolError.malformed("private clipboard disabled") }
            onClipboardExport?(id, text)
        case .done: onDone?(); closeAll()
        case .error(let reason): throw SclereidProtocolError.guestError(reason)
        case .unknown(let field): throw SclereidProtocolError.malformed("unexpected KEYBOARD field \(field)")
        }
    }

    private func copyImage(_ id: UInt32, _ sequence: UInt32, _ slot: UInt32, _ width: UInt32,
                           _ height: UInt32, _ scale: UInt32, crop: NSRect? = nil) throws -> CGImage {
        let previous = frames[id]
        let transient = capacityScale == 2 && scale == 1 && windowForSurface(id) == nil && pendingImages[id] == nil
        guard sequence != 0, sequence == (previous?.sequence ?? 0) &+ 1,
              slot < SclereidConstants.daxSlots, previous == nil || previous?.slot == slot,
              !frames.contains(where: { $0.key != id && $0.value.slot == slot }),
              width > 0, height > 0, CGFloat(width) <= capacity.width, CGFloat(height) <= capacity.height,
              Int(scale) == capacityScale || transient, width % scale == 0, height % scale == 0 else {
            throw SclereidProtocolError.malformed("invalid frame \(id):\(sequence) slot=\(slot) \(width)x\(height)@\(scale)")
        }
        let factor = Int(scale)
        let frame = try session.copyFrameImage(slot: slot, width: width, height: height, scale: scale,
            cropX: Int(crop?.minX ?? 0) * factor, cropY: Int(crop?.minY ?? 0) * factor,
            cropWidth: crop.map { Int($0.width) * factor }, cropHeight: crop.map { Int($0.height) * factor })
        guard let image = makeCGImage(from: frame) else { throw GraftError.sessionFailed("无法创建窗口图像") }
        frames[id] = (sequence, slot)
        return image
    }

    private func applyLimits(_ state: RootWindowState) {
        guard let role = roles[state.surface] else { return }
        state.applyLimits(capacity: capacity, capacityScale: capacityScale,
                          appMin: role.minimum, appMax: role.maximum)
    }

    private func presentRoot(_ id: UInt32, role: RootRole, size: NSSize, margin: NSSize,
                             generation: UInt32, image: CGImage) {
        let first = roots[id] == nil
        let state = roots[id] ?? RootWindowState(surface: id, title: appName, size: size, host: self)
        let window = state.window
        if first {
            roots[id] = state
            state.resizeGeneration = role.generation
        } else {
            // A configure-only commit can still reference an old attachment. Accept a
            // different answer only once repeated and settled after this exact resize.
            guard generation == state.resizeGeneration, !state.resizeTick else { return }
            if let pending = state.pendingSize, pending != size {
                guard !state.view.inLiveResize, window.bounded(size) == size else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if state.mismatch?.size != size { state.mismatch = (size, now) }
                guard let mismatch = state.mismatch, now - mismatch.since >= 0.5 else { return }
            }
        }
        state.mismatch = nil
        state.pendingSize = nil
        state.margin = margin
        applyLimits(state)
        let bounded = window.bounded(size)
        if bounded != size {
            state.enforceBounds()
            guard first else { return }
        } else {
            state.knownSize = size
            if state.view.bounds.size != size { state.applyContentSize(size) }
        }
        state.view.imageSize = size
        state.view.image = image
        if first {
            if let origin = role.origin { window.setFrameOrigin(origin) } else { window.center() }
            window.makeFirstResponder(state.view)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.display()
            geometryChanged(id)
            presentChildren(id)
        }
        state.view.displayIfNeeded()
        CATransaction.flush()
    }

    private func presentChildren(_ parent: UInt32) {
        for (id, placement) in placements where placement.parent == parent && pendingImages[id] != nil {
            presentPopup(id)
        }
    }

    private func presentPopup(_ id: UInt32) {
        guard let placement = placements[id], let parent = windowForSurface(placement.parent),
              let image = pendingImages.removeValue(forKey: id) else { return }
        let popup: PopupWindowState
        if let existing = popups[id] { popup = existing }
        else {
            popup = PopupWindowState(surface: id, parentWindow: parent, placement: placement.origin,
                                     size: placement.size, host: self)
            popups[id] = popup
            popupOrder.append(id)
            reportSurfaceCount()
        }
        popup.view.image = image
        popup.view.displayIfNeeded()
        CATransaction.flush()
        presentChildren(id)
    }

    func windowForSurface(_ surface: UInt32) -> NSWindow? {
        if let root = roots[surface] { return root.window }
        return popups[surface]?.window
    }

    @objc private func screenChanged() {
        for id in roots.keys { geometryChanged(id) }
    }

    func geometryChanged(_ id: UInt32) {
        guard let root = roots[id], !closed else { return }
        for child in popupOrder where placements[child]?.parent == id { popups[child]?.reposition() }
        let window = root.window
        guard window.isVisible, let screen = window.screen,
              let area = WindowInput.workArea(surface: id, visible: screen.visibleFrame,
                  content: window.contentRect(forFrameRect: window.frame)), area != root.workArea else { return }
        root.workArea = area
        send(area)
    }

    private func removeBranch(_ id: UInt32) {
        for (child, placement) in placements where placement.parent == id { removeBranch(child) }
        roles[id]?.minimum = .zero
        roles[id]?.maximum = .zero
        if let root = roots.removeValue(forKey: id) {
            roles[id] = RootRole(generation: root.resizeGeneration, origin: root.window.frame.origin)
            root.host = nil
            root.window.delegate = nil
            root.window.contentView = nil
            root.window.close()
        } else if placements.removeValue(forKey: id) != nil {
            popups.removeValue(forKey: id)?.close()
            pendingImages[id] = nil
            popupOrder.removeAll { $0 == id }
            frames[id] = nil
        }
    }

    public func closeAll() {
        guard !closed else { return }
        closed = true
        NotificationCenter.default.removeObserver(self)
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor); self.keyUpMonitor = nil }
        for id in roles.keys { removeBranch(id) }
        roles.removeAll()
        frames.removeAll()
        reportSurfaceCount()
    }

    private func reportSurfaceCount() {
        let count = roles.count + popups.count
        guard count != lastSurfaceCount else { return }
        lastSurfaceCount = count
        onSurfaceCountChanged?(count)
        if count == 0 { onAllSurfacesClosed?() }
    }

    // MARK: - Input from AppKit views

    func motion(surface: UInt32, x: Int32, y: Int32) {
        guard let view = windowForSurface(surface)?.contentView, x >= 0, y >= 0,
              CGFloat(x) < view.bounds.width, CGFloat(y) < view.bounds.height else { return }
        send(.motion(surface: surface, x: x, y: y))
    }

    func mouseDown(surface: UInt32, x: Int32, y: Int32, point: NSPoint) {
        guard let window = windowForSurface(surface) else { return }
        var id: UInt32 = 0
        if let root = roots[surface] {
            id = nextPressID
            nextPressID = id == Int32.max ? 1 : id + 1
            root.press = WindowPress(id: id, start: point, origin: window.frame.origin, latest: point)
        }
        motion(surface: surface, x: x, y: y)
        send(.leftButton(surface: surface, down: true, pressID: id))
    }

    func drag(surface: UInt32, point: NSPoint) -> Bool {
        guard let root = roots[surface] else { return false }
        root.press?.latest = point
        guard let destination = root.press?.destination else { return false }
        root.window.setFrameOrigin(destination)
        return true
    }

    func mouseUp(surface: UInt32, x: Int32, y: Int32) {
        guard windowForSurface(surface) != nil else { return }
        roots[surface]?.press = nil
        send(.leftButton(surface: surface, down: false, pressID: 0))
    }

    func rightMouseDown(surface: UInt32, x: Int32, y: Int32) {
        guard windowForSurface(surface) != nil else { return }
        send(.rightDown(surface: surface, x: x, y: y))
    }

    func rightMouseUp(surface: UInt32, x: Int32, y: Int32) {
        guard windowForSurface(surface) != nil else { return }
        send(.rightUp(surface: surface, x: x, y: y))
    }

    func otherMouseDown(surface: UInt32, button: Int32, x: Int32, y: Int32) {
        guard (2...7).contains(button), windowForSurface(surface) != nil else { return }
        motion(surface: surface, x: x, y: y)
        send(.pointerButton(surface: surface, code: UInt32(272 + button), down: true))
    }

    func otherMouseUp(surface: UInt32, button: Int32, x: Int32, y: Int32) {
        guard (2...7).contains(button), windowForSurface(surface) != nil else { return }
        send(.pointerButton(surface: surface, code: UInt32(272 + button), down: false))
    }

    func scroll(surface: UInt32, x: Int32, y: Int32, dx: CGFloat, dy: CGFloat, precise: Bool) {
        let horizontal = WindowInput.scrollAxis(dx, precise: precise)
        let vertical = WindowInput.scrollAxis(dy, precise: precise)
        guard horizontal != 0 || vertical != 0, windowForSurface(surface) != nil else { return }
        motion(surface: surface, x: x, y: y)
        send(.scroll(surface: surface, dx120: horizontal, dy120: vertical))
    }

    private func keyboardTarget(_ root: UInt32) -> UInt32 {
        for id in popupOrder.reversed() {
            var ancestor = id
            while let placement = placements[ancestor] { ancestor = placement.parent }
            if ancestor == root { return id }
        }
        return root
    }

    func key(surface: UInt32, code: UInt32, down: Bool) {
        guard roots[surface] != nil else { return }
        send(.key(surface: keyboardTarget(surface), code: code, down: down))
    }

    func flagsChanged(surface: UInt32, key: UInt16, flags: NSEvent.ModifierFlags) {
        guard let root = roots[surface], let modifier = WindowInput.modifiers[key] else { return }
        let wasDown = root.heldModifiers.contains(key)
        let down: Bool
        if !flags.contains(modifier.flag) { down = false }
        else if modifier.side == 0 { down = true }
        else {
            let pair = WindowInput.modifiers.values.filter { $0.flag == modifier.flag }.reduce(UInt(0)) { $0 | $1.side }
            down = flags.rawValue & pair != 0 ? flags.rawValue & modifier.side != 0 : !wasDown
        }
        guard down != wasDown else { return }
        if down { root.heldModifiers.insert(key) } else { root.heldModifiers.remove(key) }
        self.key(surface: surface, code: modifier.code, down: down)
    }

    func focus(surface: UInt32) {
        guard let root = roots[surface] else { return }
        root.heldModifiers.removeAll()
        geometryChanged(surface)
        send(.focus(surface: surface))
    }

    func blur(surface: UInt32) {
        guard let root = roots[surface] else { return }
        root.press = nil
        root.heldModifiers.removeAll()
        send(.blur(surface: keyboardTarget(surface)))
    }

    func resize(surface: UInt32, width: Int, height: Int) {
        guard roots[surface] != nil, width > 0, height > 0 else { return }
        send(.resize(surface: surface, width: UInt32(width), height: UInt32(height)))
    }

    func close(surface: UInt32) {
        guard roots[surface] != nil else { return }
        send(.close(surface: surface))
    }
}
