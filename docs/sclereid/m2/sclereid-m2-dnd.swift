import AppKit

// Only the drag pasteboard supplied by AppKit. Never inspect the general board.
func plain(_ board: NSPasteboard) -> String? {
    guard let items = board.pasteboardItems, items.count == 1,
          items[0].types.contains(.string) else { return nil }
    for type in items[0].types {
        let t = type.rawValue.lowercased()
        if t.contains("promise") || t.contains("url") || t.contains("filenames") || t == "public.file-contents" { return nil }
    }
    guard let text = items[0].string(forType: .string), (1...96).contains(text.utf8.count),
          !text.utf8.contains(0) else { return nil }
    return text
}

final class Zone: NSView, NSDraggingSource, NSWindowDelegate {
    var label = "Drop text here, or drag Alpine text out"
    var entered: Int?
    var down: NSPoint?
    var exporting = false
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill(); bounds.fill()
        (label as NSString).draw(in: bounds.insetBy(dx: 16, dy: 24), withAttributes: [
            .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 17)])
    }
    // One synchronous transaction at a time; the supervisor bounds port waits.
    func rpc(_ op: String, _ point: NSPoint = .zero, text: String? = nil) -> String {
        let data = text.map { " " + Data($0.utf8).base64EncodedString() } ?? ""
        FileHandle.standardOutput.write(Data("\(op) \(Int(point.x)) \(Int(point.y))\(data)\n".utf8))
        guard let reply = readLine() else { exit(1) }
        return reply
    }
    func position(_ info: NSDraggingInfo) -> NSPoint {
        window == nil ? info.draggingLocation : convert(info.draggingLocation, from: nil)
    }
    func leave() {
        if entered != nil { entered = nil; _ = rpc("X") }
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        leave()
        let point = position(info)
        guard !exporting, bounds.contains(point), info.draggingSourceOperationMask.contains(.copy),
              let value = plain(info.draggingPasteboard), rpc("E", point, text: value) == "Y" else { return [] }
        entered = info.draggingSequenceNumber
        return .copy
    }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let point = position(info)
        guard entered == info.draggingSequenceNumber, bounds.contains(point),
              info.draggingSourceOperationMask.contains(.copy), rpc("M", point) == "Y" else { return [] }
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { leave() }
    override func draggingEnded(_ sender: NSDraggingInfo) { leave() }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        guard draggingUpdated(info) == .copy else { leave(); return false }
        entered = nil
        let ok = rpc("D", position(info)) == "Y"
        label = ok ? "Wayland received COPY. Drag back out to verify." : "Drop failed"
        needsDisplay = true
        return ok
    }
    override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }
    override func mouseUp(with event: NSEvent) { down = nil }
    func source(_ point: NSPoint) -> NSPasteboardItem? {
        guard bounds.contains(point), !exporting, entered == nil else { return nil }
        let reply = rpc("B", point)
        guard reply.hasPrefix("T "), let bytes = Data(base64Encoded: String(reply.dropFirst(2))),
              let text = String(data: bytes, encoding: .utf8) else { return nil }
        exporting = true
        let writer = NSPasteboardItem()
        guard writer.setString(text, forType: .string) else { complete([]); return nil }
        return writer
    }
    override func mouseDragged(with event: NSEvent) {
        guard let point = down else { return }; down = nil
        guard let writer = source(point) else { return }
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(NSRect(origin: point, size: NSSize(width: 160, height: 26)),
            contents: NSImage(size: NSSize(width: 160, height: 26), flipped: false) { rect in
                ("Wayland text" as NSString).draw(in: rect, withAttributes: [.foregroundColor: NSColor.labelColor]); return true
            })
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { complete(operation) }
    func complete(_ operation: NSDragOperation) {
        guard exporting else { return }
        exporting = false
        let copied = operation == .copy
        let ok = rpc(copied ? "C" : "X") == "Y"
        label = copied && ok ? "AppKit copied Wayland text" : "Cancelled"
        needsDisplay = true
        if CommandLine.arguments.contains("--check") { precondition(ok) }
    }
    func windowWillClose(_ notification: Notification) { leave(); complete([]); NSApp.terminate(nil) }
}

precondition(CommandLine.arguments.contains("--native-dnd"))
let app = NSApplication.shared
let zone = Zone(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
if CommandLine.arguments.contains("--check") {
    final class MockDraggingInfo: NSObject, NSDraggingInfo {
        let board: NSPasteboard
        let mask: NSDragOperation
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { mask }
        var draggingLocation = NSPoint(x: 40, y: 28)
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { board }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
        init(_ board: NSPasteboard, _ mask: NSDragOperation) { self.board = board; self.mask = mask }
    }
    let b = NSPasteboard.withUniqueName(); defer { b.releaseGlobally() }
    let info = MockDraggingInfo(b, .copy)
    func checkSource(_ expected: String, _ action: NSDragOperation) {
        let item = zone.source(info.draggingLocation)!
        precondition(item.types == [.string] && item.string(forType: .string)!.utf8.elementsEqual(expected.utf8))
        zone.complete(action)
    }
    checkSource("Alpine Wayland → Mac", [])
    for bad in ["", "a\0b", String(repeating: "λ", count: 49)] {
        b.clearContents(); b.setString(bad, forType: .string)
        precondition(zone.draggingEntered(info).isEmpty)
    }
    for type in [NSPasteboard.PasteboardType.fileURL, .URL, .init("com.apple.NSFilePromiseItemMetaData")] {
        let mixed = NSPasteboardItem(); mixed.setString("test", forType: .string); mixed.setData(Data(), forType: type)
        b.clearContents(); b.writeObjects([mixed]); precondition(zone.draggingEntered(info).isEmpty)
    }
    b.clearContents(); b.writeObjects(["one" as NSString, "two" as NSString]); precondition(zone.draggingEntered(info).isEmpty)
    b.clearContents(); b.setString("cancel", forType: .string)
    precondition(zone.draggingEntered(MockDraggingInfo(b, .move)).isEmpty)
    precondition(zone.draggingEntered(info) == .copy); zone.draggingExited(info)
    precondition(!zone.performDragOperation(info))
    checkSource("Alpine Wayland → Mac", .copy)
    for text in ["Mac → Alpine 交换", String(repeating: "λ", count: 48)] {
        b.clearContents(); b.setString(text, forType: .string)
        precondition(zone.draggingEntered(info) == .copy)
        info.draggingLocation.x += 12
        precondition(zone.draggingUpdated(info) == .copy && zone.performDragOperation(info))
        checkSource(text, .copy)
    }
} else {
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: zone.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.delegate = zone
    window.title = "M2 • Wayland DnD • COPY only"
    window.contentView = zone; zone.registerForDraggedTypes([.string])
    window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); app.run()
}
