// Drives Xcode's DeviceHub app through accessibility, for the Duo tour workflow.
//   devicehub dump               print the window's buttons (description and frame)
//   devicehub press <desc>       press the first element whose description or help matches, e.g. "Partially Open";
//                                when none does, print DeviceHub's whole tree (printTree) and exit 2
//   devicehub has <desc> [secs]  exit 0 as soon as press's own lookup finds that element, asking again in this one
//                                process until secs (default 0: once) have passed; 2 when it never did, 1 when DeviceHub
//                                never ran. What real-unfold-place.yml waits on after opening DeviceHub.
//
// has used to walk the whole tree, in a new process each time, after a 1.5 s sleep, and only then look; press stopped
// at the first match. On #919's run 46877190257 the wait ran to its 20 s cap on 3 of 5 places (one `has` took over 10 s
// on 0.12, 0.31 and 0.83) though every first press found Closed, and 0.66's dump listed Closed 7 s after its wait gave
// up. Now both use one lookup (`find`), which visits each element once and stops at the first match, each accessibility
// call gives up after 1 s instead of the system's 6, and has asks again every 0.25 s in one process.
import AppKit
import ApplicationServices
import Foundation

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    AXUIElementCopyAttributeValue(e, a as CFString, &v)
    return v
}

func str(_ e: AXUIElement, _ a: String) -> String {
    (attr(e, a) as? String) ?? ""
}

func children(_ e: AXUIElement) -> [AXUIElement] {
    (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func frame(_ e: AXUIElement) -> String {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return "\(Int(p.x)),\(Int(p.y)) \(Int(s.width))x\(Int(s.height))"
}

// DeviceHub's NSRunningApplication reports pid -1, so find the process by its executable path.
func deviceHubPID() -> pid_t? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-f", "DeviceHub.app/Contents/MacOS"]
    let out = Pipe()
    p.standardOutput = out
    try? p.run()
    p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return text.split(separator: "\n").compactMap { pid_t($0) }.first
}

// Depth-first, in the order press has always searched, each element once, stopping at the first whose description
// or help is `query` (nil: every element, for dump). DeviceHub's application element lists itself among its children,
// so a walk that doesn't skip what it has seen goes down that loop to its depth cap and fans out through the menu bar at
// every level: 65,095 elements in 60 s without finishing, on a Mac whose DeviceHub has 382 (0.3 s) once each is visited
// once. That walk is why one `has` took over 10 s on main's places. `each` gets each element with its depth.
func find(_ root: AXUIElement, _ query: String?, _ each: (AXUIElement, Int) -> Void = { _, _ in }) -> AXUIElement? {
    var seen = Set<AXUIElement>()
    func visit(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
        guard seen.insert(e).inserted else { return nil }
        each(e, depth)
        if let query, str(e, kAXDescriptionAttribute) == query || str(e, kAXHelpAttribute) == query { return e }
        guard depth < 40 else { return nil }
        for c in children(e) { if let hit = visit(c, depth + 1) { return hit } }
        return nil
    }
    return visit(root, 0)
}

// The whole tree press looked in, one element a line, indented by depth: role (and subrole), title, description, help,
// value, frame. Printed once, when a press finds no control: main's run 47040260751, 0.31 (job 144040931322), pressed
// Open four times, then at the early unfold found no "Open" control, and nothing said what DeviceHub's window showed
// instead (collapsed, another set of postures, a sheet over it). Each element once, as `find` visits them (the
// application lists itself among its children); at most `limit` lines; the step's log keeps them.
func printTree(_ root: AXUIElement, limit: Int = 400) {
    var count = 0
    print("DeviceHub's window, as press saw it (role | title | description | help | value | frame):")
    _ = find(root, nil) { e, depth in
        count += 1
        guard count <= limit else { return }
        let sub = str(e, kAXSubroleAttribute)
        let role = str(e, kAXRoleAttribute) + (sub.isEmpty ? "" : "/" + sub)
        let value = (attr(e, kAXValueAttribute) as? String).map { String($0.prefix(60)) } ?? ""
        let fields = [role, str(e, kAXTitleAttribute), str(e, kAXDescriptionAttribute), str(e, kAXHelpAttribute), value, frame(e)]
        print(String(repeating: "  ", count: min(depth, 20)) + fields.joined(separator: " | "))
    }
    print(count > limit ? "... \(count - limit) more (\(count) elements)" : "(\(count) elements)")
}

func now() -> Double { Date().timeIntervalSince1970 }

guard AXIsProcessTrusted() else { print("not trusted for accessibility"); exit(3) }
let args = CommandLine.arguments
let command = args.count > 1 ? args[1] : "dump"
let started = now()
let deadline = started + (command == "has" && args.count > 3 ? Double(args[3]) ?? 0 : 0)
var pid = deviceHubPID()
while pid == nil && now() < deadline { usleep(250_000); pid = deviceHubPID() }
guard let pid else { print("no DeviceHub process"); exit(1) }
let root = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(root, 1.0)
// SwiftUI and Catalyst apps build their accessibility tree only once an assistive client asks. press and dump give it
// 1.5 s; has asks at once and again until its time is up.
AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
if command != "has" { usleep(1_500_000) }

switch command {
case "has":
    let query = args[2]
    var asks = 1
    while find(root, query) == nil {
        guard now() < deadline else {
            print(String(format: "not found: %@ (asked %d times in %.1f s)", query, asks, now() - started))
            exit(2)
        }
        usleep(250_000)
        asks += 1
    }
    print(String(format: "has %@ (asked %d times in %.1f s)", query, asks, now() - started))
case "press":
    let query = args[2]
    guard let e = find(root, query) else {
        print("not found: \(query)")
        printTree(root)
        exit(2)
    }
    let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
    print("pressed \(query): \(result.rawValue)")
    exit(result == .success ? 0 : 4)
default:
    _ = find(root, nil) { e, _ in
        if str(e, kAXRoleAttribute) == "AXButton" {
            print(str(e, kAXDescriptionAttribute), "|", str(e, kAXHelpAttribute), "|", frame(e))
        }
    }
}
