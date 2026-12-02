import AppKit
import ApplicationServices

// Drives and inspects the running app through Accessibility without activating it, so it can be checked while
// someone else is using the Mac. Nothing here sends input to the frontmost app.
//
//   swiftc -O scripts/axdrive.swift -o /tmp/axdrive
//   "build/SMB History.app/Contents/MacOS/SMBHistory" <folder> -StayInBackground YES &   # opens its window without taking focus
//     add -finderExtensionOfferDeclined YES for a copy outside Applications: its Finder question would wait for an answer
//   screencapture -x -o -l <window id> shot.png                   # captures the window even when covered
//
// The terminal running this needs the Accessibility permission. Menu items act on the main window, which a
// background app does not have: use `press` on the window's own controls instead.
//
// axdrive press <pid> <label>        -> AXPress a control of the first window
// axdrive select <pid> <label>...    -> select the rows with those labels
// axdrive act <pid> <label> <action> -> perform a named accessibility action (e.g. Open)
// axdrive resize <pid> <w> <h>       -> resize the first window
// axdrive front                      -> name of the frontmost app
// axdrive windows <pid>              -> CGWindowIDs of the app's normal windows
// axdrive menu <pid> <Menu> <Item>   -> AXPress a menu item, no activation
// axdrive close <pid>                -> press the first window's close button
// axdrive disclose <pid> <label>     -> expand or collapse the row with that label
// axdrive tree <pid> [depth]         -> role/title/value dump of the first window
let args = CommandLine.arguments
func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v as? T : nil
}
func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) ?? [] }

func label(_ e: AXUIElement) -> [String] {
    [attr(e, kAXTitleAttribute) as String?, attr(e, kAXDescriptionAttribute) as String?, attr(e, kAXValueAttribute) as String?].compactMap { $0 }
}
/// Depth-first: the first element whose title, description or value equals `text` (a trailing * means starts with, * on both ends means contains), with its ancestors.
func find(_ e: AXUIElement, _ text: String, _ path: [AXUIElement] = []) -> [AXUIElement]? {
    let inner = text.hasPrefix("*") && text.hasSuffix("*") && text.count > 2 ? String(text.dropFirst().dropLast()) : nil
    let prefix = inner == nil && text.hasSuffix("*") ? String(text.dropLast()) : nil
    if label(e).contains(where: { inner.map($0.contains) ?? prefix.map($0.hasPrefix) ?? ($0 == text) }) { return path + [e] }
    for c in children(e) { if let hit = find(c, text, path + [e]) { return hit } }
    return nil
}
func window(_ pid: String) -> AXUIElement {
    (attr(AXUIElementCreateApplication(pid_t(pid)!), kAXWindowsAttribute) as [AXUIElement]?)![0]
}
if ["press", "select", "act", "resize", "close", "disclose"].contains(args[1]) {
    let win = window(args[2])
    switch args[1] {
    case "disclose": // axdrive disclose <pid> <row label>   (toggle the disclosure triangle of that row)
        guard let hit = find(win, args[3]), let row = hit.last(where: { (attr($0, kAXRoleAttribute) as String?) == "AXRow" }) else { print("not found"); exit(1) }
        let open: Bool = attr(row, kAXDisclosingAttribute) ?? false
        print("disclose:", AXUIElementSetAttributeValue(row, kAXDisclosingAttribute as CFString, !open as CFBoolean).rawValue)
    case "press":   // axdrive press <pid> <label>
        guard let hit = find(win, args[3]) else { print("not found"); exit(1) }
        print("press:", AXUIElementPerformAction(hit.last!, kAXPressAction as CFString).rawValue)
    case "select":  // axdrive select <pid> <row label> [more labels...]   (replaces the selection)
        var rows: [AXUIElement] = []
        var table: AXUIElement?
        for text in args[3...] {
            guard let hit = find(win, text), let i = hit.lastIndex(where: { (attr($0, kAXRoleAttribute) as String?) == "AXRow" }) else { print("not found: \(text)"); exit(1) }
            rows.append(hit[i]); table = hit[i - 1]
        }
        print("select:", AXUIElementSetAttributeValue(table!, kAXSelectedRowsAttribute as CFString, rows as CFArray).rawValue)
    case "act":     // axdrive act <pid> <label> <action name>   (a named accessibility action, e.g. Open)
        guard let hit = find(win, args[3]) else { print("not found"); exit(1) }
        var names: CFArray?; AXUIElementCopyActionNames(hit.last!, &names)
        let all = names as? [String] ?? []
        guard let action = all.first(where: { $0 == args[4] || $0.contains("Name:\(args[4])") }) else { print("actions:", all); exit(1) }
        print("act:", AXUIElementPerformAction(hit.last!, action as CFString).rawValue)
    case "resize":  // axdrive resize <pid> <w> <h>
        var size = CGSize(width: Double(args[3])!, height: Double(args[4])!)
        print("resize:", AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!).rawValue)
    case "close":   // axdrive close <pid>   (the window's close button)
        guard let button: AXUIElement = attr(win, kAXCloseButtonAttribute) else { print("no close button"); exit(1) }
        print("close:", AXUIElementPerformAction(button, kAXPressAction as CFString).rawValue)
    default: break
    }
    exit(0)
}
switch args[1] {
case "front":
    print(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")
case "windows":
    let pid = Int(args[2])!
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
    for w in list where w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 {
        let b = w[kCGWindowBounds as String] as! [String: Any]
        if (b["Height"] as? Double ?? 0) > 100 { print(w[kCGWindowNumber as String]!, w[kCGWindowIsOnscreen as String] ?? 0, b) }
    }
case "menu":
    let app = AXUIElementCreateApplication(pid_t(args[2])!)
    guard let bar: AXUIElement = attr(app, kAXMenuBarAttribute) else { print("no menu bar (AX not trusted? \(AXIsProcessTrusted()))"); exit(1) }
    for top in children(bar) where (attr(top, kAXTitleAttribute) as String?) == args[3] {
        for menu in children(top) { for item in children(menu) where (attr(item, kAXTitleAttribute) as String?) == args[4] {
            print("press:", AXUIElementPerformAction(item, kAXPressAction as CFString).rawValue); exit(0)
        } }
    }
    print("not found"); exit(1)
case "tree":
    let app = AXUIElementCreateApplication(pid_t(args[2])!)
    let maxDepth = args.count > 3 ? Int(args[3])! : 6
    func dump(_ e: AXUIElement, _ d: Int) {
        let role: String = attr(e, kAXRoleAttribute) ?? "?"
        let title: String = attr(e, kAXTitleAttribute) ?? ""
        let desc: String = attr(e, kAXDescriptionAttribute) ?? ""
        let value = (attr(e, kAXValueAttribute) as Any?).map { "\($0)" } ?? ""
        print(String(repeating: "  ", count: d) + [role, title, desc, String(value.prefix(60))].filter { !$0.isEmpty }.joined(separator: " | "))
        if d < maxDepth { children(e).forEach { dump($0, d + 1) } }
    }
    (attr(app, kAXWindowsAttribute) as [AXUIElement]? ?? []).prefix(1).forEach { dump($0, 0) }
default: exit(2)
}
