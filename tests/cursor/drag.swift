import AppKit

let pid = pid_t(CommandLine.arguments[1])!
let seconds = Double(CommandLine.arguments[2])!

var bounds = CGRect.zero
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for info in windows where (info[kCGWindowOwnerPID as String] as? pid_t) == pid && (info[kCGWindowLayer as String] as? Int) == 0 {
    let b = info[kCGWindowBounds as String] as! [String: CGFloat]
    bounds = CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)
}
if bounds.width < 400 {
    print("no window")
    exit(2)
}
NSRunningApplication(processIdentifier: pid)?.activate()
usleep(300_000)

let saved = CGEvent(source: nil)!.location
let source = CGEventSource(stateID: .hidSystemState)
func post(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
}
func showing(_ want: NSCursor) -> Bool {
    guard let cursor = NSCursor.currentSystem else { return false }
    return cursor.hotSpot == want.hotSpot && cursor.image.size == want.image.size
}

let center = CGPoint(x: bounds.midX + 100, y: bounds.midY)
var dragging = 0
var draggingWrong = 0
var released = 0
var releasedWrong = 0
for _ in 0..<5 {
    post(.mouseMoved, center)
    usleep(150_000)
    post(.leftMouseDown, center)
    usleep(100_000)
    let start = Date()
    while Date().timeIntervalSince(start) < seconds / 5 {
        let t = Date().timeIntervalSince(start)
        post(.leftMouseDragged, CGPoint(x: center.x + 220 * sin(t * 6), y: center.y + 140 * sin(t * 8.6)))
        for _ in 0..<4 {
            usleep(1_000)
            dragging += 1
            if !showing(.closedHand) { draggingWrong += 1 }
        }
    }
    post(.leftMouseUp, CGEvent(source: nil)!.location)
    usleep(20_000)
    let up = Date()
    while Date().timeIntervalSince(up) < 0.1 {
        usleep(1_000)
        released += 1
        if !showing(.openHand) { releasedWrong += 1 }
    }
}
post(.mouseMoved, saved)
print("while dragging: \(dragging - draggingWrong) of \(dragging) samples the closed hand, \(draggingWrong) not")
print("after letting go: \(released - releasedWrong) of \(released) samples the open hand, \(releasedWrong) not")
