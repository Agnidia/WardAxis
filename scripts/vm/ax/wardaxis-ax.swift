// Presses and reads WardAxis controls through the Accessibility API, so the VM checks
// (run-checks.sh) can take the in-app steps themselves. Built on the development Mac by
// serve-build.sh and run only in the test VM.
//
// Usage: wardaxis-ax COMMAND
//   check                       exit 0 when this process may use Accessibility
//   prompt                      ask macOS to list the process that started this one under
//                               Privacy & Security -> Accessibility, switched off; exit as check
//   press ID                    press the control with accessibility identifier ID, once
//                               it can be pressed (up to 30 s)
//   click ID                    click the middle of the control ID with the pointer, for one
//                               that takes no effect from a press; only while that point
//                               belongs to the app
//   press-title TITLE           press the button or menu item titled TITLE, such as a
//                               confirmation dialog's button or "Quit WardAxis"
//   count-title TITLE           print how many buttons are titled TITLE
//   set ID on|off               turn the switch ID on or off once it can be changed (up
//                               to 30 s); nothing when it already is
//   state ID                    print on or off for the switch ID
//   value ID                    print the texts of the element ID, separated by " | "
//   wait ID TEXT [SECONDS]      wait until one text of ID is TEXT (default 20 s)
//   wait-contains ID TEXT [S]   wait until a text of ID contains TEXT
//   enabled ID                  exit 0 when the control ID can be pressed
//   present ID                  exit 0 when the element ID is on screen (no wait)
//   dump                        print role, identifier, title and description of each
//                               element, indented, to find what a step should press
// The target is the running app with bundle ID $WARDAXIS_BUNDLE_ID (default: the app in
// /Applications/WardAxis.app). Exits 1 on a failed check, 2 on bad usage, 3 when the
// element is not found in time.
//
// Trust boundary: it reads and presses only elements of that one app, and a walk of its
// tree is bounded in depth and node count, so a deep or cyclic tree cannot hang it. It
// needs the Accessibility permission of the process that starts it; in the VM that is
// sshd-keygen-wrapper, granted only there (docs/TEST-DEVICES.md).

import AppKit
import ApplicationServices

let maximumDepth = 60
let maximumNodes = 20_000

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("wardaxis-ax: \(message)\n".utf8))
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

/// A locked screen makes an app list itself as its own child; dropping that entry keeps
/// the walk from spending its whole node budget on one element.
func children(_ element: AXUIElement) -> [AXUIElement] {
    ((attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter { !CFEqual($0, element) }
}

/// Breadth-first, so the first match is the shallowest one, and bounded.
func find(in root: AXUIElement, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var visited = 0
    while !queue.isEmpty, visited < maximumNodes {
        let (element, depth) = queue.removeFirst()
        visited += 1
        if matches(element) {
            return element
        }
        if depth < maximumDepth {
            queue.append(contentsOf: children(element).map { ($0, depth + 1) })
        }
    }
    return nil
}

func bundleID() -> String {
    if let id = ProcessInfo.processInfo.environment["WARDAXIS_BUNDLE_ID"], !id.isEmpty {
        return id
    }
    guard let id = Bundle(path: "/Applications/WardAxis.app")?.bundleIdentifier else {
        fail("no /Applications/WardAxis.app and no WARDAXIS_BUNDLE_ID")
    }
    return id
}

func appElement() -> AXUIElement {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID()).first else {
        fail("WardAxis is not running", code: 3)
    }
    return AXUIElementCreateApplication(app.processIdentifier)
}

/// Waits for the element, since a tab or dialog may still be appearing.
func element(id: String, timeout: TimeInterval = 10) -> AXUIElement {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let found = find(in: appElement(), where: { string($0, kAXIdentifierAttribute) == id }) {
            return found
        }
        Thread.sleep(forTimeInterval: 0.5)
    } while Date() < deadline
    fail("no element \(id)", code: 3)
}

/// The visible texts of the element and its descendants: values, titles, descriptions.
func texts(of element: AXUIElement) -> [String] {
    var parts: [String] = []
    _ = find(in: element) { node in
        for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            if let value = string(node, name), !value.isEmpty, !parts.contains(value) {
                parts.append(value)
            }
        }
        return parts.count >= 50
    }
    return parts
}

func isOn(_ element: AXUIElement) -> Bool {
    (attribute(element, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
}

/// Waits until the control can be pressed: a switch stays disabled while its extension
/// is still being approved.
func enabledElement(id: String, timeout: TimeInterval = 30) -> AXUIElement {
    let deadline = Date().addingTimeInterval(timeout)
    var control = element(id: id)
    while !isEnabled(control), Date() < deadline {
        Thread.sleep(forTimeInterval: 0.5)
        control = element(id: id)
    }
    return control
}

/// SwiftUI names a dialog button by its description, AppKit by its title: either counts.
func isTitled(_ node: AXUIElement, _ title: String, roles: Set<String>) -> Bool {
    guard let role = string(node, kAXRoleAttribute), roles.contains(role) else { return false }
    return string(node, kAXTitleAttribute) == title || string(node, kAXDescriptionAttribute) == title
}

/// Waits for a text of the element to satisfy `matches`, then exits.
func waitForText(id: String, expected: String, seconds limit: String?, matches: (String) -> Bool) -> Never {
    let deadline = Date().addingTimeInterval(seconds(limit, default: 20))
    var last: [String] = []
    repeat {
        last = texts(of: element(id: id))
        if last.contains(where: matches) {
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.5)
    } while Date() < deadline
    fail("\(id) reads '\(last.joined(separator: " | "))', not '\(expected)'")
}

func isEnabled(_ element: AXUIElement) -> Bool {
    (attribute(element, kAXEnabledAttribute) as? Bool) ?? false
}

/// A SwiftUI alert button returns attributeUnsupported (-25205) although its press took
/// effect: the alert tears down while the call runs. The press counts as delivered; every
/// caller in run-checks.sh checks the effect (toggle state, check-state.sh) right after.
func press(_ element: AXUIElement, _ name: String) {
    guard isEnabled(element) else { fail("\(name) is disabled") }
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    guard result == .success || result == .attributeUnsupported else {
        fail("pressing \(name) failed (\(result.rawValue))")
    }
}

/// Refuses a point that another app covers, so the click cannot reach that app.
func click(_ element: AXUIElement, _ name: String) {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID()).first else {
        fail("WardAxis is not running", code: 3)
    }
    app.activate()
    Thread.sleep(forTimeInterval: 0.5)
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let extent = attribute(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(extent as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
    else { fail("\(name) has no frame") }
    let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
          let hit, AXUIElementGetPid(hit, &owner) == .success, owner == app.processIdentifier
    else { fail("\(name) is covered") }
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            fail("no mouse event")
        }
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
    }
}

func seconds(_ argument: String?, default value: TimeInterval) -> TimeInterval {
    guard let argument else { return value }
    guard let parsed = TimeInterval(argument), parsed > 0, parsed <= 600 else { fail("bad SECONDS \(argument)", code: 2) }
    return parsed
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail("usage: wardaxis-ax COMMAND; see the header of wardaxis-ax.swift", code: 2) }
let operands = Array(arguments.dropFirst())
func operand(_ index: Int) -> String {
    guard operands.indices.contains(index) else { fail("\(command): missing operand", code: 2) }
    return operands[index]
}

switch command {
case "check":
    exit(AXIsProcessTrusted() ? 0 : 1)
case "prompt":
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    exit(AXIsProcessTrustedWithOptions(options) ? 0 : 1)
case "press":
    press(enabledElement(id: operand(0)), operand(0))
case "click":
    click(enabledElement(id: operand(0)), operand(0))
case "press-title":
    let title = operand(0)
    let roles: Set<String> = [kAXButtonRole as String, kAXMenuItemRole as String, kAXPopUpButtonRole as String]
    let deadline = Date().addingTimeInterval(10)
    repeat {
        if let target = find(in: appElement(), where: { isTitled($0, title, roles: roles) }) {
            press(target, title)
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.5)
    } while Date() < deadline
    fail("no button \(title)", code: 3)
case "count-title":
    let title = operand(0)
    var count = 0
    _ = find(in: appElement()) { node in
        if isTitled(node, title, roles: [kAXButtonRole as String]) {
            count += 1
        }
        return false
    }
    print(count)
case "set":
    let target = operand(0)
    guard ["on", "off"].contains(operand(1)) else { fail("set: on or off", code: 2) }
    let control = enabledElement(id: target)
    if isOn(control) != (operand(1) == "on") {
        press(control, target)
    }
case "state":
    print(isOn(element(id: operand(0))) ? "on" : "off")
case "value":
    print(texts(of: element(id: operand(0))).joined(separator: " | "))
case "wait":
    let expected = operand(1)
    waitForText(id: operand(0), expected: expected, seconds: operands.count > 2 ? operands[2] : nil) {
        $0.caseInsensitiveCompare(expected) == .orderedSame
    }
case "wait-contains":
    let expected = operand(1)
    waitForText(id: operand(0), expected: expected, seconds: operands.count > 2 ? operands[2] : nil) {
        $0.localizedCaseInsensitiveContains(expected)
    }
case "enabled":
    exit(isEnabled(element(id: operand(0))) ? 0 : 1)
case "present":
    let id = operand(0)
    exit(find(in: appElement(), where: { string($0, kAXIdentifierAttribute) == id }) == nil ? 1 : 0)
case "dump":
    var lines = 0
    func walk(_ node: AXUIElement, _ depth: Int) {
        guard depth < maximumDepth, lines < 2000 else { return }
        lines += 1
        let fields = [kAXRoleAttribute, kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .map { string(node, $0) ?? "" }
        print(String(repeating: "  ", count: depth) + fields.joined(separator: " | "))
        children(node).forEach { walk($0, depth + 1) }
    }
    walk(appElement(), 0)
default:
    fail("unknown command \(command)", code: 2)
}
