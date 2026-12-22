// Acceptance helper: window ownership and hit testing are checked by the host.
import AppKit
import ApplicationServices
import Foundation
let args = CommandLine.arguments
let trusted = AXIsProcessTrusted(), allowed = CGPreflightPostEventAccess()
let locked = (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
print("CG_POST ax=\(trusted) post=\(allowed) locked=\(locked)")
guard !locked else { exit(2) }
if args.count == 2 && args[1] == "--preflight" { exit(trusted && allowed ? 0 : 1) }
guard trusted, allowed, args.count == 7, let window = Int64(args[2]), (1...Int64(UInt32.max)).contains(window), let pid = Int32(args[1]), pid > 0 else { exit(1) }
let points = args.dropFirst(3).compactMap(Double.init)
guard points.count == 4, points.allSatisfy(\.isFinite) else { exit(1) }
let a = CGPoint(x: points[0], y: points[1]), b = CGPoint(x: points[2], y: points[3])
guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window)) as? [[String: Any]],
      info.first?[kCGWindowOwnerPID as String] as? Int32 == pid else { exit(1) }
guard let top = NSScreen.screens.first?.frame.maxY else { exit(1) }
guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { exit(1) }
let original = CGPoint(x: NSEvent.mouseLocation.x, y: top - NSEvent.mouseLocation.y)
var eventNumber: Int64 = 1
func restoreCursor() {
    _ = CGWarpMouseCursorPosition(original)
}
func post(_ kind: CGEventType, _ p: CGPoint) {
    // postToPid delivers motion but macOS 14 drops posted mouse-down edges.
    // Post to the HID tap after verifying the fixture owns the foreground.
    guard let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                          mouseType: kind, mouseCursorPosition: p, mouseButton: .left) else { exit(1) }
    e.setIntegerValueField(CGEventField(rawValue: 51)!, value: window)
    e.setIntegerValueField(.mouseEventClickState, value: 1)
    e.setIntegerValueField(.mouseEventButtonNumber, value: 0)
    e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: window)
    e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: window)
    e.setIntegerValueField(.mouseEventNumber, value: eventNumber)
    eventNumber += 1
    e.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.045)
}
post(.mouseMoved, a); post(.leftMouseDown, a)
if a != b { for i in 1...12 { let t = CGFloat(i)/12; post(.leftMouseDragged, CGPoint(x: a.x+t*(b.x-a.x), y: a.y+t*(b.y-a.y))) } }
post(.leftMouseUp, b)
Thread.sleep(forTimeInterval: 0.05)
restoreCursor()
