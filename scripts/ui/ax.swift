import ApplicationServices
import AppKit
// Drives an app the way assistive technology does: finds elements by their accessibility name and acts on them.
// usage: ax <pid> tree [maxDepth] | find <text> | press <text> [nth] | set <text> <value> | confirm <text> | menu <item>
func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v as? T : nil
}
func kids(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) ?? [] }
func describe(_ e: AXUIElement) -> (role: String, text: String) {
    let role: String = attr(e, kAXRoleAttribute) ?? "?"
    let parts: [String?] = [attr(e, kAXDescriptionAttribute), attr(e, kAXTitleAttribute), attr(e, kAXValueAttribute) as String?, attr(e, kAXIdentifierAttribute)]
    return (role, parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " | "))
}
func walk(_ e: AXUIElement, depth: Int = 0, max: Int = 40, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
    if !visit(e, depth) { return false }
    if depth >= max { return true }
    for k in kids(e) { if !walk(k, depth: depth + 1, max: max, visit) { return false } }
    return true
}
let args = CommandLine.arguments
guard args.count >= 3, let pid = Int32(args[1]) else { print("usage"); exit(2) }
guard AXIsProcessTrusted() else { print("NOT TRUSTED for accessibility"); exit(3) }
let app = AXUIElementCreateApplication(pid)
func matches(_ text: String) -> [AXUIElement] {
    var out: [AXUIElement] = []
    _ = walk(app) { e, _ in
        let d = describe(e)
        if d.text.localizedCaseInsensitiveContains(text), d.role != "AXWindow", d.role != "AXApplication", d.role != "AXMenuBar" { out.append(e) }
        return true
    }
    return out
}
switch args[2] {
case "tree":
    let maxDepth = args.count > 3 ? Int(args[3]) ?? 40 : 40
    _ = walk(app, max: maxDepth) { e, depth in
        let d = describe(e)
        if d.role == "AXMenuBar" { return true }
        if !d.text.isEmpty || ["AXButton", "AXTextField", "AXSheet", "AXRadioButton", "AXCheckBox"].contains(d.role) {
            print(String(repeating: " ", count: min(depth, 12)) + d.role.replacingOccurrences(of: "AX", with: "") + ": " + d.text.prefix(150))
        }
        return true
    }
case "find":
    let m = matches(args[3]); print(m.count)
    for e in m.prefix(40) { let d = describe(e); print(" ", d.role, "|", d.text.prefix(160)) }
case "press":
    let m = matches(args[3]).filter { e in
        var names: CFArray?
        return AXUIElementCopyActionNames(e, &names) == .success && ((names as? [String]) ?? []).contains(kAXPressAction as String)
    }
    let n = args.count > 4 ? Int(args[4]) ?? 0 : 0
    guard n < m.count else { print("NOT FOUND (\(m.count) pressable matches)"); exit(1) }
    let r = AXUIElementPerformAction(m[n], kAXPressAction as CFString)
    print(r == .success ? "pressed: \(describe(m[n]).text.prefix(100))" : "FAILED \(r.rawValue)"); exit(r == .success ? 0 : 1)
case "set":
    guard let e = matches(args[3]).first(where: { describe($0).role == "AXTextField" }) else { print("NOT FOUND"); exit(1) }
    let r = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, args[4] as CFString)
    print(r == .success ? "set" : "FAILED \(r.rawValue)"); exit(r == .success ? 0 : 1)
case "confirm":
    guard let e = matches(args[3]).first(where: { describe($0).role == "AXTextField" }) else { print("NOT FOUND"); exit(1) }
    let r = AXUIElementPerformAction(e, kAXConfirmAction as CFString)
    print(r == .success ? "confirmed" : "FAILED \(r.rawValue)"); exit(r == .success ? 0 : 1)
case "click":
    // A real mouse click sent to this app only, at the middle of the element.
    guard let e = matches(args[3]).first else { print("NOT FOUND"); exit(1) }
    var pv: CFTypeRef?, sv: CFTypeRef?
    AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv); AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv)
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &pt); AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    let at = CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)
    for t in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: t, mouseCursorPosition: at, mouseButton: .left)?.postToPid(pid); usleep(60_000)
    }
    print("clicked", at)
case "value":
    // What a text field currently holds.
    guard let e = matches(args[3]).first(where: { describe($0).role == "AXTextField" }) else { print("NOT FOUND"); exit(1) }
    print((attr(e, kAXValueAttribute) as String?) ?? "(none)", "| focused:", (attr(e, kAXFocusedAttribute) as Bool?) ?? false)
case "type":
    // Real key events sent to this app only (not to whatever is in front): focus the field, clear it, type, press Return.
    guard let e = matches(args[3]).first(where: { describe($0).role == "AXTextField" }) else { print("NOT FOUND"); exit(1) }
    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, "" as CFString)
    usleep(200_000)
    let src = CGEventSource(stateID: .privateState)
    func key(_ code: CGKeyCode, _ text: String?) {
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            if let text { let u = Array(text.utf16); ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            ev.postToPid(pid); usleep(8_000)
        }
    }
    for ch in args[4] { key(0, String(ch)) }
    usleep(300_000)
    if !(args.count > 5 && args[5] == "--no-return") { key(36, nil) }
    print("typed")
case "menu":
    var hit: AXUIElement?
    _ = walk(app) { e, _ in
        if describe(e).role == "AXMenuItem", (attr(e, kAXTitleAttribute) as String?) == args[3] { hit = e; return false }
        return true
    }
    guard let hit else { print("NOT FOUND"); exit(1) }
    let r = AXUIElementPerformAction(hit, kAXPressAction as CFString)
    print(r == .success ? "menu item chosen" : "FAILED \(r.rawValue)")
default: print("unknown")
}
