// Acceptance helper: window ownership and hit testing are checked by the host.
import AppKit
import ApplicationServices
import Darwin
import Dispatch
import Foundation
let args = CommandLine.arguments
let trusted = AXIsProcessTrusted(), allowed = CGPreflightPostEventAccess()
let locked = (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
print("CG_POST ax=\(trusted) post=\(allowed) locked=\(locked)")
guard !locked else { exit(2) }
if args.count == 2 && args[1] == "--preflight" { exit(trusted && allowed ? 0 : 1) }
guard trusted, allowed, args.count == 7, let targetWindow = Int64(args[2]), (1...Int64(UInt32.max)).contains(targetWindow), let pid = Int32(args[1]), pid > 0 else { exit(1) }
let window = targetWindow
let points = args.dropFirst(3).compactMap(Double.init)
guard points.count == 4, points.allSatisfy(\.isFinite) else { exit(1) }
let a = CGPoint(x: points[0], y: points[1]), b = CGPoint(x: points[2], y: points[3])
guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window)) as? [[String: Any]],
      info.first?[kCGWindowOwnerPID as String] as? Int32 == pid else { exit(1) }
guard let top = NSScreen.screens.first?.frame.maxY else { exit(1) }
guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { exit(1) }
let original = CGPoint(x: NSEvent.mouseLocation.x, y: top - NSEvent.mouseLocation.y)

var eventNumber: Int64 = 1
var lastPoint = original
let stateLock = NSLock()
var syntheticLeftDown = false
var cursorNeedsRestore = false
var cleanedUp = false

func makeEvent(_ kind: CGEventType, _ p: CGPoint, source: CGEventSource? = CGEventSource(stateID: .hidSystemState)) -> CGEvent? {
    guard let e = CGEvent(mouseEventSource: source,
                          mouseType: kind, mouseCursorPosition: p, mouseButton: .left) else { return nil }
    e.setIntegerValueField(CGEventField(rawValue: 51)!, value: window)
    e.setIntegerValueField(.mouseEventClickState, value: 1)
    e.setIntegerValueField(.mouseEventButtonNumber, value: 0)
    e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: window)
    e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: window)
    e.setIntegerValueField(.mouseEventNumber, value: eventNumber)
    eventNumber += 1
    return e
}

// Never call with stateLock already held. Safe to run from atexit or a signal source.
func cleanup() {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard !cleanedUp else { return }
    cleanedUp = true
    let release = syntheticLeftDown
    let restore = cursorNeedsRestore
    syntheticLeftDown = false
    cursorNeedsRestore = false
    if release {
        let up = makeEvent(.leftMouseUp, lastPoint) ?? makeEvent(.leftMouseUp, lastPoint, source: nil)
        if let up {
            up.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
    if restore { _ = CGWarpMouseCursorPosition(original) }
}

func post(_ kind: CGEventType, _ p: CGPoint) -> Bool {
    // postToPid delivers motion but macOS 14 drops posted mouse-down edges.
    // Post to the HID tap after verifying the fixture owns the foreground.
    stateLock.lock()
    if cleanedUp {
        stateLock.unlock()
        return false
    }
    guard let e = makeEvent(kind, p) else {
        stateLock.unlock()
        return false
    }
    if kind == .leftMouseDown { syntheticLeftDown = true }
    lastPoint = p
    e.post(tap: .cghidEventTap)
    if kind == .leftMouseUp { syntheticLeftDown = false }
    stateLock.unlock()
    Thread.sleep(forTimeInterval: 0.045)
    return true
}

func abortAfterFailure() -> Never {
    cleanup()
    exit(1)
}

var signalSources: [DispatchSourceSignal] = []
func installCleanupHandlers() {
    _ = atexit(cleanup)
    let queue = DispatchQueue(label: "sclereid.m2.post.cleanup")
    for code in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
        _ = signal(code, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: code, queue: queue)
        source.setEventHandler {
            cleanup()
            _exit(128 + code)
        }
        source.resume()
        signalSources.append(source)
    }
}

installCleanupHandlers()
stateLock.lock()
cursorNeedsRestore = true
stateLock.unlock()
guard post(.mouseMoved, a) else { abortAfterFailure() }
guard post(.leftMouseDown, a) else { abortAfterFailure() }
if a != b {
    for i in 1...12 {
        let t = CGFloat(i)/12
        guard post(.leftMouseDragged, CGPoint(x: a.x+t*(b.x-a.x), y: a.y+t*(b.y-a.y))) else { abortAfterFailure() }
    }
}
guard post(.leftMouseUp, b) else { abortAfterFailure() }
Thread.sleep(forTimeInterval: 0.05)
cleanup()
