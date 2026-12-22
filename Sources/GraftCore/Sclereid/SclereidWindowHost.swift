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

private let sclereidKeyCodes: [UInt16: UInt32] = [
    0: 30, 1: 31, 2: 32, 3: 33, 4: 35, 5: 34, 6: 44, 7: 45, 8: 46, 9: 47,
    11: 48, 12: 16, 13: 17, 14: 18, 15: 19, 16: 21, 17: 20,
    18: 2, 19: 3, 20: 4, 21: 5, 22: 7, 23: 6, 24: 13, 25: 10, 26: 8, 27: 12,
    28: 9, 29: 11, 30: 27, 31: 24, 32: 22, 33: 26, 34: 23, 35: 25, 36: 28,
    37: 38, 38: 36, 39: 40, 40: 37, 41: 39, 42: 43, 43: 51, 44: 53, 45: 49,
    46: 50, 47: 52, 48: 15, 49: 57, 50: 41, 51: 14, 53: 1,
    115: 102, 116: 104, 117: 111, 119: 107, 121: 109,
    123: 105, 124: 106, 125: 108, 126: 103
]

final class SclereidInputView: NSView {
    weak var host: SclereidWindowHost?
    var surface: UInt32 = 0
    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .none
        context.draw(image, in: bounds)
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

    override func mouseEntered(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.motion(surface: surface, x: x, y: y)
    }

    override func mouseDragged(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.motion(surface: surface, x: x, y: y)
    }

    override func rightMouseDragged(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.motion(surface: surface, x: x, y: y)
    }

    override func otherMouseDragged(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.motion(surface: surface, x: x, y: y)
    }

    override func mouseDown(with event: NSEvent) {
        let (x, y) = guestPoint(for: event)
        host?.mouseDown(surface: surface, x: x, y: y)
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
        host?.scroll(surface: surface, x: x, y: y, event: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let code = sclereidKeyCodes[event.keyCode] else { return }
        if event.isARepeat { return }
        host?.key(surface: surface, code: code, down: true)
    }

    override func keyUp(with event: NSEvent) {
        guard let code = sclereidKeyCodes[event.keyCode] else { return }
        host?.key(surface: surface, code: code, down: false)
    }

    override func flagsChanged(with event: NSEvent) {
        host?.flagsChanged(surface: surface, event: event)
    }
}

private final class SclereidRootWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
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
    var closeRequested = false
    var appMin = NSSize.zero
    var appMax = NSSize.zero
    var frameCapacity: NSSize?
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

    func applyLimits(capacity: NSSize, capacityScale: Int) {
        let cap = frameCapacity ?? NSSize(
            width: capacity.width / CGFloat(max(1, capacityScale)),
            height: capacity.height / CGFloat(max(1, capacityScale))
        )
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

    func bounded(_ size: NSSize) -> NSSize {
        let hi = window.contentMaxSize
        let lo = window.contentMinSize
        return NSSize(
            width: min(max(size.width, lo.width), hi.width),
            height: min(max(size.height, lo.height), hi.height)
        )
    }

    func applyContentSize(_ size: NSSize) {
        applyingFrame = true
        window.setContentSize(size)
        applyingFrame = false
    }

    func windowDidResize(_ notification: Notification) {
        guard !applyingFrame else { return }
        guard let size = window.contentView?.bounds.size else { return }
        let boundedSize = bounded(size)
        if boundedSize != size {
            applyContentSize(boundedSize)
            return
        }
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
            self.resizeGeneration += 1
            self.host?.resize(surface: self.surface, width: Int(pending.width), height: Int(pending.height))
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !closeRequested {
            closeRequested = true
            host?.close(surface: surface)
        }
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
    var parentWindow: NSWindow?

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
        window.display()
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

    private var roots: [UInt32: RootWindowState] = [:]
    private var popups: [UInt32: PopupWindowState] = [:]
    private var pendingPopupPlacements: [UInt32: (parent: UInt32, x: Int32, y: Int32, width: UInt32, height: UInt32)] = [:]
    private var pendingPopupImages: [UInt32: SclereidFrameImage] = [:]
    private var pressIDs: [UInt32: UInt32] = [:]
    private var nextPressID: UInt32 = 1
    private var modifierStates: [UInt16: Bool] = [:]
    private var capacity = NSSize(width: 896, height: 720)
    private var capacityScale = 1
    private var lastSurfaceCount = 0
    private var keyUpMonitor: Any?
    private var closed = false

    public init(session: SclereidSession, appName: String) {
        self.session = session
        self.appName = appName
        super.init()
        installKeyUpMonitor()
    }

    deinit {
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
        }
    }

    private func installKeyUpMonitor() {
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, let window = event.window,
                  let state = self.roots.values.first(where: { $0.window === window }),
                  window.isKeyWindow,
                  window.firstResponder === state.view,
                  let code = sclereidKeyCodes[event.keyCode] else {
                return event
            }
            self.key(surface: state.surface, code: code, down: false)
            return nil
        }
    }

    public func handle(_ event: SclereidGuestEvent) {
        guard !closed else { return }
        switch event {
        case .open:
            break
        case .closed(let surface):
            if roots[surface] != nil {
                removeRoot(surface)
            } else if popups[surface] != nil {
                removePopup(surface)
            } else {
                pendingPopupPlacements.removeValue(forKey: surface)
                pendingPopupImages.removeValue(forKey: surface)
            }
        case .unmap(let surface):
            if roots[surface] != nil {
                removeRoot(surface)
            } else if popups[surface] != nil {
                removePopup(surface)
            }
        case .popupPlacement(let surface, let parent, let x, let y, let width, let height):
            pendingPopupPlacements[surface] = (parent, x, y, width, height)
            _ = createOrUpdatePopup(surface: surface)
        case .popupOffset:
            break
        case .pixels(let surface, let sequence, let slot, let width, let height, let scale):
            updatePopup(surface: surface, sequence: sequence, slot: slot, width: width, height: height, scale: scale)
        case .rootPixels(let surface, let sequence, let slot, let width, let height,
                         let scale, let x, let y, let contentWidth, let contentHeight, let configureGeneration):
            updateRoot(
                surface: surface, sequence: sequence, slot: slot, width: width, height: height,
                scale: scale, x: x, y: y, contentWidth: contentWidth, contentHeight: contentHeight,
                configureGeneration: configureGeneration
            )
        case .sizeLimits(let surface, let minWidth, let minHeight, let maxWidth, let maxHeight):
            if let state = roots[surface] {
                state.appMin = NSSize(width: CGFloat(minWidth), height: CGFloat(minHeight))
                state.appMax = NSSize(width: CGFloat(maxWidth), height: CGFloat(maxHeight))
                state.applyLimits(capacity: capacity, capacityScale: capacityScale)
                if let view = state.window.contentView {
                    let size = view.bounds.size
                    let bounded = state.bounded(size)
                    if bounded != size {
                        state.window.setContentSize(bounded)
                    }
                }
            }
        case .capacity(let width, let height, let scale):
            capacity = NSSize(width: max(1, CGFloat(width)), height: max(1, CGFloat(height)))
            capacityScale = max(1, Int(scale))
            for state in roots.values {
                state.applyLimits(capacity: capacity, capacityScale: capacityScale)
            }
        case .clipboardExport, .done, .error, .unknown:
            break
        }
    }

    /// Closes every native window without waiting for the guest (used when the
    /// frame port drops or the VM exits).
    public func closeAll() {
        guard !closed else { return }
        closed = true
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
            self.keyUpMonitor = nil
        }
        for popup in popups.values {
            popup.close()
        }
        popups.removeAll()
        pendingPopupPlacements.removeAll()
        pendingPopupImages.removeAll()
        for state in roots.values {
            state.window.delegate = nil
            state.window.contentView = nil
            state.window.close()
        }
        roots.removeAll()
        pressIDs.removeAll()
        modifierStates.removeAll()
        reportSurfaceCount(force: true)
    }

    private func reportSurfaceCount(force: Bool = false) {
        let count = roots.count + popups.count
        if force || count != lastSurfaceCount {
            lastSurfaceCount = count
            onSurfaceCountChanged?(count)
        }
        if count == 0 {
            onAllSurfacesClosed?()
        }
    }

    private func removeRoot(_ surface: UInt32, report: Bool = true) {
        guard let state = roots.removeValue(forKey: surface) else { return }
        let childPopups = popups.filter { $0.value.parentWindow === state.window }.map(\.key)
        for child in childPopups {
            removePopup(child, report: false)
        }
        pressIDs.removeValue(forKey: surface)
        state.window.delegate = nil
        state.window.contentView = nil
        state.window.close()
        if report {
            reportSurfaceCount()
        }
    }

    private func removePopup(_ surface: UInt32, report: Bool = true) {
        if let popup = popups.removeValue(forKey: surface) {
            let nested = popups.filter { $0.value.parentWindow === popup.window }.map(\.key)
            for child in nested {
                removePopup(child, report: false)
            }
            popup.close()
        }
        pendingPopupPlacements.removeValue(forKey: surface)
        pendingPopupImages.removeValue(forKey: surface)
        pressIDs.removeValue(forKey: surface)
        if report {
            reportSurfaceCount()
        }
    }

    private func createOrUpdatePopup(surface: UInt32) -> PopupWindowState? {
        guard let placement = pendingPopupPlacements[surface],
              let parentWindow = windowForSurface(placement.parent) else {
            return popups[surface]
        }
        let size = NSSize(width: max(1, CGFloat(placement.width)), height: max(1, CGFloat(placement.height)))
        if let existing = popups[surface] {
            existing.parentWindow?.removeChildWindow(existing.window)
            existing.parentWindow = parentWindow
            existing.placement = NSPoint(x: CGFloat(placement.x), y: CGFloat(placement.y))
            existing.size = size
            existing.window.setContentSize(size)
            parentWindow.addChildWindow(existing.window, ordered: .above)
            existing.reposition()
            if let imageFrame = pendingPopupImages.removeValue(forKey: surface),
               let image = makeCGImage(from: imageFrame) {
                existing.view.image = image
            }
            return existing
        }
        let popup = PopupWindowState(
            surface: surface,
            parentWindow: parentWindow,
            placement: NSPoint(x: CGFloat(placement.x), y: CGFloat(placement.y)),
            size: size,
            host: self
        )
        popups[surface] = popup
        if let imageFrame = pendingPopupImages.removeValue(forKey: surface),
           let image = makeCGImage(from: imageFrame) {
            popup.view.image = image
        }
        reportSurfaceCount()
        return popup
    }

    private func windowForSurface(_ surface: UInt32) -> NSWindow? {
        if let root = roots[surface] { return root.window }
        if let popup = popups[surface] { return popup.window }
        return nil
    }

    private func updatePopup(
        surface: UInt32,
        sequence: UInt32,
        slot: UInt32,
        width: UInt32,
        height: UInt32,
        scale: UInt32
    ) {
        defer { try? session.send(.surfaceAck(surface: surface, sequence: sequence)) }
        guard let imageFrame = try? session.copyFrameImage(
            slot: slot, width: width, height: height, scale: scale
        ), let image = makeCGImage(from: imageFrame) else {
            return
        }
        if let popup = popups[surface] ?? createOrUpdatePopup(surface: surface) {
            popup.view.image = image
            popup.view.needsDisplay = true
            popup.view.displayIfNeeded()
            CATransaction.flush()
        } else {
            pendingPopupImages[surface] = imageFrame
        }
    }

    private func updateRoot(
        surface: UInt32,
        sequence: UInt32,
        slot: UInt32,
        width: UInt32,
        height: UInt32,
        scale: UInt32,
        x: Int32,
        y: Int32,
        contentWidth: UInt32,
        contentHeight: UInt32,
        configureGeneration: UInt32
    ) {
        let scaleValue = max(1, min(2, Int(scale)))
        let fullWidth = Int(width)
        let fullHeight = Int(height)
        guard x >= 0, y >= 0, contentWidth > 0, contentHeight > 0,
              fullWidth <= SclereidConstants.maxSurfaceWidth,
              fullHeight <= SclereidConstants.maxSurfaceHeight else {
            try? session.send(.surfaceAck(surface: surface, sequence: sequence))
            return
        }
        let cropX = Int(x) * scaleValue
        let cropY = Int(y) * scaleValue
        let cropWidth = Int(contentWidth) * scaleValue
        let cropHeight = Int(contentHeight) * scaleValue
        guard let imageFrame = try? session.copyFrameImage(
            slot: slot,
            width: width,
            height: height,
            scale: scale,
            cropX: cropX,
            cropY: cropY,
            cropWidth: cropWidth,
            cropHeight: cropHeight
        ), let image = makeCGImage(from: imageFrame) else {
            try? session.send(.surfaceAck(surface: surface, sequence: sequence))
            return
        }

        let size = NSSize(width: imageFrame.pointWidth, height: imageFrame.pointHeight)
        let state: RootWindowState
        if let existing = roots[surface] {
            state = existing
        } else {
            state = RootWindowState(surface: surface, title: appName, size: size, host: self)
            roots[surface] = state
            state.window.center()
            NSApp.activate(ignoringOtherApps: true)
            state.window.makeKeyAndOrderFront(nil)
            state.window.makeFirstResponder(state.view)
            state.window.display()
            reportSurfaceCount()
        }

        let now = ProcessInfo.processInfo.systemUptime
        if let pending = state.pendingSize,
           pending != size,
           configureGeneration == state.resizeGeneration,
           !state.resizeTick,
           !state.view.inLiveResize,
           state.bounded(size) == size {
            if state.mismatch?.size != size {
                state.mismatch = (size, now)
            } else if let mismatch = state.mismatch, now - mismatch.since >= 0.5 {
                state.pendingSize = nil
            }
        }
        if configureGeneration < state.resizeGeneration ||
            (state.pendingSize != nil && (state.resizeTick || state.pendingSize != size)) {
            try? session.send(.surfaceAck(surface: surface, sequence: sequence))
            return
        }
        state.mismatch = nil
        state.frameCapacity = NSSize(
            width: (capacity.width - CGFloat(fullWidth)) / CGFloat(max(1, capacityScale)) + size.width,
            height: (capacity.height - CGFloat(fullHeight)) / CGFloat(max(1, capacityScale)) + size.height
        )
        state.applyLimits(capacity: capacity, capacityScale: capacityScale)
        state.pendingSize = nil
        if state.bounded(size) != size {
            state.applyContentSize(state.bounded(size))
            try? session.send(.surfaceAck(surface: surface, sequence: sequence))
            return
        }
        if state.view.bounds.size != size {
            state.knownSize = size
            state.applyContentSize(size)
        }
        state.view.image = image
        state.view.needsDisplay = true
        state.view.displayIfNeeded()
        CATransaction.flush()
        try? session.send(.surfaceAck(surface: surface, sequence: sequence))
    }

    // MARK: - Input from AppKit views

    func motion(surface: UInt32, x: Int32, y: Int32) {
        guard surface != 0 else { return }
        try? session.send(.motion(surface: surface, x: x, y: y))
    }

    func mouseDown(surface: UInt32, x: Int32, y: Int32) {
        try? session.send(.motion(surface: surface, x: x, y: y))
        let pressID = nextPressID
        nextPressID &+= 1
        pressIDs[surface] = pressID
        try? session.send(.leftButton(surface: surface, down: true, pressID: pressID))
    }

    func mouseUp(surface: UInt32, x: Int32, y: Int32) {
        let pressID = pressIDs.removeValue(forKey: surface) ?? 0
        try? session.send(.leftButton(surface: surface, down: false, pressID: pressID))
    }

    func rightMouseDown(surface: UInt32, x: Int32, y: Int32) {
        try? session.send(.motion(surface: surface, x: x, y: y))
        try? session.send(.rightDown(surface: surface, x: x, y: y))
    }

    func rightMouseUp(surface: UInt32, x: Int32, y: Int32) {
        try? session.send(.rightUp(surface: surface, x: x, y: y))
    }

    func otherMouseDown(surface: UInt32, button: Int32, x: Int32, y: Int32) {
        try? session.send(.motion(surface: surface, x: x, y: y))
        try? session.send(.pointerButton(surface: surface, code: UInt32(272 + max(2, button)), down: true))
    }

    func otherMouseUp(surface: UInt32, button: Int32, x: Int32, y: Int32) {
        try? session.send(.pointerButton(surface: surface, code: UInt32(272 + max(2, button)), down: false))
    }

    func scroll(surface: UInt32, x: Int32, y: Int32, event: NSEvent) {
        try? session.send(.motion(surface: surface, x: x, y: y))
        func axisValue(_ delta: CGFloat) -> Int32 {
            let scaled = delta > 0 ? -max(1, min(120, delta * 10)) : max(1, min(120, -delta * 10))
            return Int32(clamping: Int(scaled))
        }
        let dx = axisValue(event.scrollingDeltaX)
        let dy = axisValue(event.scrollingDeltaY)
        if dx != 0 || dy != 0 {
            try? session.send(.scroll(surface: surface, dx120: dx, dy120: dy))
        }
    }

    func key(surface: UInt32, code: UInt32, down: Bool) {
        try? session.send(.key(surface: surface, code: code, down: down))
    }

    func flagsChanged(surface: UInt32, event: NSEvent) {
        let keyCode = event.keyCode
        let modifiers: [(UInt16, UInt32, NSEvent.ModifierFlags)] = [
            (56, 42, .shift), (60, 54, .shift),
            (59, 29, .control), (62, 97, .control),
            (58, 56, .option), (61, 100, .option),
            (55, 125, .command), (54, 126, .command),
            (57, 58, .capsLock)
        ]
        guard let match = modifiers.first(where: { $0.0 == keyCode }) else { return }
        let down = event.modifierFlags.contains(match.2)
        if modifierStates[keyCode] != down {
            modifierStates[keyCode] = down
            try? session.send(.key(surface: surface, code: match.1, down: down))
        }
    }

    func focus(surface: UInt32) {
        modifierStates.removeAll()
        try? session.send(.focus(surface: surface))
    }

    func blur(surface: UInt32) {
        modifierStates.removeAll()
        try? session.send(.blur(surface: surface))
    }

    func resize(surface: UInt32, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        try? session.send(.resize(
            surface: surface,
            width: UInt32(clamping: width),
            height: UInt32(clamping: height)
        ))
    }

    func close(surface: UInt32) {
        try? session.send(.close(surface: surface))
    }
}
