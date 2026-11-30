import AppKit

// hover <pid> <seconds> <x>,<y>,<cursor>... : points in the window, and the cursor each should show.
let pid = pid_t(CommandLine.arguments[1])!
let seconds = Double(CommandLine.arguments[2])!
let cursors: [String: NSCursor] = [
    "arrow": .arrow, "pointer": .pointingHand, "open": .openHand, "text": .iBeam, "resize": .resizeLeftRight,
]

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

// No click brings the window to the front here, and only the front app's cursor shows.
let app = AXUIElementCreateApplication(pid)
AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
usleep(600_000)
var front: CFTypeRef?
AXUIElementCopyAttributeValue(app, kAXFrontmostAttribute as CFString, &front)
if front as? Bool != true {
    print("the window is not in front; the terminal needs the Accessibility permission")
    exit(2)
}

let saved = CGEvent(source: nil)!.location
let source = CGEventSource(stateID: .hidSystemState)
func move(_ p: CGPoint) {
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
}
func showing(_ want: NSCursor) -> Bool {
    guard let cursor = NSCursor.currentSystem else { return false }
    return cursor.hotSpot == want.hotSpot && cursor.image.size == want.image.size
}

for arg in CommandLine.arguments[3...] {
    let parts = arg.split(separator: ",").map(String.init)
    let center = CGPoint(x: bounds.minX + Double(parts[0])!, y: bounds.minY + Double(parts[1])!)
    let want = cursors[parts[2]]!
    move(center)
    usleep(300_000)
    var samples = 0
    var wrong = 0
    let start = Date()
    while Date().timeIntervalSince(start) < seconds {
        let t = Date().timeIntervalSince(start)
        move(CGPoint(x: center.x + 3 * sin(t * 9), y: center.y + 3 * sin(t * 13)))
        for _ in 0..<4 {
            usleep(1_000)
            samples += 1
            if !showing(want) { wrong += 1 }
        }
    }
    print("hovering \(parts[0]),\(parts[1]): \(samples - wrong) of \(samples) samples the \(parts[2]) cursor, \(wrong) not")
}
move(saved)
