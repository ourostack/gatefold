// Drives Xcode's DeviceHub app through accessibility, for the Duo tour workflow.
//   devicehub dump          print the window's buttons (description and frame)
//   devicehub press <desc>  press the first element whose description or help matches, e.g. "Partially Open"; when
//                           none does, print DeviceHub's whole tree (printTree) and exit 2
//   devicehub has <desc>    exit 0 when press would find that element, 2 when it wouldn't (the same lookup, no press):
//                           what real-unfold-place.yml waits on after opening DeviceHub. `dump` lists AXButtons only,
//                           and listed none 20 s after the open on main's places, green or red (run 46847953337).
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

guard AXIsProcessTrusted() else { print("not trusted for accessibility"); exit(3) }
guard let pid = deviceHubPID() else { print("no DeviceHub process"); exit(1) }
let root = AXUIElementCreateApplication(pid)
// SwiftUI and Catalyst apps build their accessibility tree only once an assistive client asks.
AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
usleep(1_500_000)
var all: [AXUIElement] = []
var depths: [Int] = []
func walk(_ e: AXUIElement, _ depth: Int) {
    all.append(e)
    depths.append(depth)
    if depth < 40 { children(e).forEach { walk($0, depth + 1) } }
}
walk(root, 0)

// The whole tree press looked in, one element a line, indented by depth: role (and subrole), title, description, help,
// value, frame. Printed once, when a press finds no control: main's run 47040260751, 0.31 (job 144040931322), pressed
// Open four times, then at the early unfold found no "Open" control, and nothing said what DeviceHub's window showed
// instead (collapsed, another set of postures, a sheet over it). At most `limit` lines; the step's log keeps them.
func printTree(limit: Int = 400) {
    print("DeviceHub's window, as press saw it (\(all.count) elements; role | title | description | help | value | frame):")
    for (i, e) in all.prefix(limit).enumerated() {
        let sub = str(e, kAXSubroleAttribute)
        let role = str(e, kAXRoleAttribute) + (sub.isEmpty ? "" : "/" + sub)
        let value = (attr(e, kAXValueAttribute) as? String).map { String($0.prefix(60)) } ?? ""
        let fields = [role, str(e, kAXTitleAttribute), str(e, kAXDescriptionAttribute), str(e, kAXHelpAttribute), value, frame(e)]
        print(String(repeating: "  ", count: min(depths[i], 20)) + fields.joined(separator: " | "))
    }
    if all.count > limit { print("... \(all.count - limit) more") }
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "dump" {
case "has":
    let query = args[2]
    let found = all.contains(where: { [str($0, kAXDescriptionAttribute), str($0, kAXHelpAttribute)].contains(query) })
    print(found ? "has \(query)" : "not found: \(query)")
    exit(found ? 0 : 2)
case "press":
    let query = args[2]
    guard let e = all.first(where: { [str($0, kAXDescriptionAttribute), str($0, kAXHelpAttribute)].contains(query) }) else {
        print("not found: \(query)")
        printTree()
        exit(2)
    }
    let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
    print("pressed \(query): \(result.rawValue)")
    exit(result == .success ? 0 : 4)
default:
    for e in all where str(e, kAXRoleAttribute) == "AXButton" {
        print(str(e, kAXDescriptionAttribute), "|", str(e, kAXHelpAttribute), "|", frame(e))
    }
}
