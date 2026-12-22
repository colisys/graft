import AppKit

// One inline text item. Extra rich-text or private source types are allowed, but
// file paths, URLs and promises make the whole item ineligible.
func plainItem(_ board: NSPasteboard) -> NSPasteboardItem? {
    let forbidden: Set<String> = [NSPasteboard.PasteboardType.fileURL.rawValue, "NSFilenamesPboardType", "public.file-url", "public.url", "Apple URL pasteboard type"]
    guard let items = board.pasteboardItems, items.count == 1,
          items[0].types.contains(.string),
          items[0].types.allSatisfy({ !forbidden.contains($0.rawValue) && !$0.rawValue.hasPrefix("com.apple.NSFilePromise") }) else { return nil }
    return items[0]
}
func payload(_ board: NSPasteboard) -> String? {
    guard let s = plainItem(board)?.string(forType: .string), (1...96).contains(s.utf8.count), !s.utf8.contains(0) else { return nil }
    return s
}

final class DropZone: NSBox, NSDraggingSource {
    var send: ((String) -> Void)?
    var snapshot: String?
    var rejected: (() -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.copy) && plainItem(sender.draggingPasteboard) != nil ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSourceOperationMask.contains(.copy),
              let send, let text = payload(sender.draggingPasteboard) else { rejected?(); return false }
        send(text); return true
    }
    override func mouseDown(with event: NSEvent) {} // track the subsequent drag
    override func mouseDragged(with event: NSEvent) {
        guard let text = snapshot else { return }
        let writer = NSPasteboardItem(); writer.setString(text, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(NSRect(x: 0,y: 0,width: 160,height: 26), contents: NSImage(size: NSSize(width: 160,height: 26), flipped: false) { rect in
            (text as NSString).draw(in: rect, withAttributes: [.foregroundColor: NSColor.labelColor]); return true
        })
        beginDraggingSession(with: [item], event: event, source: self)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class Panel: NSObject, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:520,height:240), styleMask:[.closable,.titled], backing:.buffered, defer:false)
    let zone = DropZone(frame:NSRect(x:18,y:66,width:484,height:90))
    let invalid = "Use one plain text item, 1–96 UTF-8 bytes; no files or URLs."
    let status = NSTextField(wrappingLabelWithString:"No Mac clipboard access until you click a clipboard button.")
    func open() {
        window.title = "Sclereid text transfer"; window.delegate = self; window.isReleasedWhenClosed = false
        let view = window.contentView!
        for (i, spec) in [("Mac clipboard → Qt", #selector(readBoard)), ("Qt → Mac clipboard", #selector(writeBoard)), ("Fetch Qt text", #selector(fetch))].enumerated() {
            let button = NSButton(title:spec.0, target:self, action:spec.1); button.frame = NSRect(x:12+i*167,y:182,width:166,height:34); view.addSubview(button)
        }
        zone.title = "Drop Mac text here → Qt clipboard  •  drag fetched Qt text out"; zone.registerForDraggedTypes([.string]); view.addSubview(zone)
        status.frame = NSRect(x:20,y:12,width:480,height:40); view.addSubview(status)
        zone.send = { [weak self] in self?.request($0) }
        zone.rejected = { [weak self] in
            if let self { self.status.stringValue = self.invalid }
        }
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
    }
    // Single outstanding, bounded guest transaction; the supervisor tears down
    // the panel and VM on protocol timeout/error. No unsolicited board writes.
    func request(_ text: String? = nil, copy: Bool = false) {
        let cmd = text.map { "IMPORT " + Data($0.utf8).base64EncodedString() } ?? "FETCH"
        FileHandle.standardOutput.write(Data((cmd+"\n").utf8))
        guard let line = readLine(), let bytes = Data(base64Encoded:line), let s = String(data:bytes,encoding:.utf8) else { NSApp.terminate(nil); return }
        zone.snapshot = s
        if copy {
            let board = NSPasteboard.general; board.clearContents()
            guard board.setString(s,forType:.string) else { status.stringValue="Mac clipboard write failed."; return }
        }
        status.stringValue = (copy ? "Copied to Mac: " : "Qt field: ") + s
    }
    @objc func readBoard() {
        guard let s = payload(.general) else { status.stringValue=invalid; return }; request(s)
    }
    @objc func writeBoard() { request(copy:true) }
    @objc func fetch() { request() }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
if CommandLine.arguments.contains("--check") {
    _ = NSApplication.shared
    let b = NSPasteboard.withUniqueName(); defer { b.releaseGlobally() }
    for (s,ok) in [("交换",true),(String(repeating:"λ",count:48),true),(String(repeating:"λ",count:49),false),("",false),("a\0b",false)] {
        b.clearContents(); b.setString(s,forType:.string); precondition((payload(b) != nil) == ok)
    }
    let mixed = NSPasteboardItem(); mixed.setString("not a file transfer",forType:.string); mixed.setData(Data(),forType:.fileURL)
    b.clearContents(); b.writeObjects([mixed]); precondition(payload(b) == nil)
    let rich = NSPasteboardItem(); rich.setString("TextEdit drag",forType:.string)
    rich.setData(Data(),forType:NSPasteboard.PasteboardType("public.rtf")); rich.setData(Data(),forType:NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8y6y4"))
    b.clearContents(); b.writeObjects([rich]); precondition(payload(b) == "TextEdit drag")
    b.clearContents(); b.writeObjects(["one" as NSString, "two" as NSString]); precondition(payload(b) == nil)
    print("TRANSFER_BOARD_POLICY_OK")

    // Drive the real NSDraggingDestination overrides without a window: a mock
    // NSDraggingInfo stands in for the drag manager's callback.
    final class MockDraggingInfo: NSObject, NSDraggingInfo {
        let board: NSPasteboard
        let mask: NSDragOperation
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { mask }
        var draggingLocation: NSPoint { .zero }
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
    let dragBoard = NSPasteboard.withUniqueName(); defer { dragBoard.releaseGlobally() }
    let zone = DropZone(frame: NSRect(x: 0, y: 0, width: 160, height: 40))
    var sent: [String] = [], rejected = 0
    zone.send = { sent.append($0) }
    zone.rejected = { rejected += 1 }

    let dyn = NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8y6y4")
    let dropText = "Mac drag 交换 λ"
    let textDrag = NSPasteboardItem()
    textDrag.setString(dropText, forType: .string)
    textDrag.setData(Data("TextEdit private drag data".utf8), forType: dyn)
    dragBoard.clearContents(); precondition(dragBoard.writeObjects([textDrag]))
    precondition(textDrag.types.count == 2 && textDrag.types.contains(.string) && textDrag.types.contains(dyn))
    precondition(zone.draggingEntered(MockDraggingInfo(dragBoard, .copy)) == .copy)
    precondition(zone.performDragOperation(MockDraggingInfo(dragBoard, .copy)))
    precondition(sent == [dropText])
    print("TRANSFER_DRAG_ACCEPT_OK types=public.utf8-plain-text,dyn.ah62d4rv4gu8y6y4 entered=copy performed=true sent=1 bytes=\(dropText.utf8.count) b64=\(Data(dropText.utf8).base64EncodedString())")

    precondition(zone.draggingEntered(MockDraggingInfo(dragBoard, .move)) == [])
    precondition(!zone.performDragOperation(MockDraggingInfo(dragBoard, .move)))
    let rejectedBeforeFile = rejected
    let fileDrag = NSPasteboardItem()
    fileDrag.setString(dropText, forType: .string)
    fileDrag.setString("file:///tmp/not-a-drop", forType: .fileURL)
    dragBoard.clearContents(); precondition(dragBoard.writeObjects([fileDrag]))
    precondition(zone.draggingEntered(MockDraggingInfo(dragBoard, .copy)) == [])
    precondition(!zone.performDragOperation(MockDraggingInfo(dragBoard, .copy)))
    precondition(rejected == rejectedBeforeFile + 1 && sent == [dropText])
    print("TRANSFER_DRAG_FILE_URL_REJECT_OK entered=none performed=false sent=unchanged")
} else {
    let app = NSApplication.shared; app.setActivationPolicy(.regular); let panel = Panel(); panel.open(); FileHandle.standardOutput.write(Data("READY\n".utf8)); app.run()
}
