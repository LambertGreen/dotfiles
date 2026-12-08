// List keyboard event taps in chain order (newest tap first): who sees keystrokes before whom.
// Run: swift scripts/macos/list-event-taps.swift [--all]
// --all also shows taps that are disabled or do not watch keys.
import AppKit
import CoreGraphics

let showAll = CommandLine.arguments.contains("--all")
var count: UInt32 = 0
CGGetEventTapList(0, nil, &count)
var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
CGGetEventTapList(count, &taps, &count)

let keyMask: UInt64 = (1 << 10) | (1 << 11) | (1 << 12)  // keyDown, keyUp, flagsChanged
let points = [0: "HID", 1: "Session", 2: "AnnotatedSession"]
print("pos  point             mode         owner")
for (i, t) in taps.enumerated() {
    let watchesKeys = (t.eventsOfInterest & keyMask) != 0
    if !showAll && !(t.enabled && watchesKeys) { continue }
    let owner = NSRunningApplication(processIdentifier: t.tappingProcess)?.localizedName
        ?? "pid \(t.tappingProcess)"
    let mode = t.options == .listenOnly ? "listen-only" : "modify"
    let point = points[Int(t.tapPoint.rawValue)] ?? "?"
    print("\(String(format: "%3d", i))  \(point.padding(toLength: 16, withPad: " ", startingAt: 0))  "
        + "\(mode.padding(toLength: 11, withPad: " ", startingAt: 0))  \(owner)"
        + (t.enabled ? "" : "  (disabled)"))
}
