import AppKit
import Foundation

/// `apvt tap` on macOS: a click at a point of the window, as mouse-down and mouse-up events put in
/// the app's own event queue. No Accessibility permission is involved: a process may always post
/// events to itself. Buttons' tracking loops, SwiftUI gestures and table selection see a click.
/// The events are handled after the agent answers (the main thread is busy answering); the
/// host waits for the screen to settle.
@MainActor
enum Tapper {
    static func tap(_ request: AgentRequest) -> AgentTapResponse {
        guard let x = request.x, let y = request.y else { return AgentTapResponse(ok: false, error: "tap: no point") }
        let window: NSWindow
        do { window = try Windows.select(request.window).window } catch {
            return AgentTapResponse(ok: false, error: (error as? AgentFailure)?.message ?? "\(error)")
        }
        // Snapshot points: from the window's top-left corner. AppKit's: from its bottom-left.
        let point = NSPoint(x: x, y: window.frame.height - y)
        let hit = window.contentView?.superview?.hitTest(point) ?? window.contentView?.hitTest(point)
        let described = hit.map(describe) ?? "nothing"
        let switchOn = hit.flatMap(switchState) ?? accessibilitySwitchState(in: window, at: point)
        if request.method == "state" { return AgentTapResponse(ok: true, method: "state", hit: described, switchOn: switchOn) }
        if request.method == "fallback" {
            var control = hit
            while let v = control, !(v is NSControl) { control = v.superview }
            if let control = control as? NSControl, !(control is NSTableView), control.isEnabled {
                control.performClick(nil)
                return AgentTapResponse(ok: true, method: "performClick", hit: described, switchOn: switchOn)
            }
            let screenPoint = window.convertPoint(toScreen: point)
            // Accessibility frames are in screen points from the top-left of the main screen.
            let flipped = NSPoint(x: screenPoint.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screenPoint.y)
            for candidate in pressable(in: window, at: flipped) where candidate.accessibilityPerformPress() {
                return AgentTapResponse(ok: true, method: "accessibilityPerformPress", hit: described, switchOn: switchOn)
            }
            let count = pressable(in: window, at: flipped).count
            return AgentTapResponse(ok: false, error: "nothing at (\(Int(x)),\(Int(y))) can be pressed through accessibility (\(count) elements there); tap without --fallback clicks it", hit: described)
        }
        let modifiers = (request.modifiers ?? []).compactMap(KeyCombo.Modifier.init(rawValue:))
        let flags = Modifiers.flags(modifiers)
        let right = request.button == "right"
        let clicks = max(1, min(request.clicks ?? 1, 3))
        let (down, up): (NSEvent.EventType, NSEvent.EventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        // The click of a person in a window that is not key first makes it so; views that do
        // not ask for that first click (a text view, SwiftUI's gestures) never see it. A click
        // of apvt's does not activate the app, so it is always given to the view.
        if !NSApp.isActive || !window.isKeyWindow, let hit { FirstMouse.accept(for: hit) }
        var events: [NSEvent] = []
        let time = ProcessInfo.processInfo.systemUptime
        for click in 1...clicks {
            // A double click is two clicks, the second with clickCount 2, within the double-click interval.
            let start = time + Double(click - 1) * 0.1
            for (type, offset) in [(down, 0.0), (up, 0.05)] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: start + offset,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: FirstMouse.eventNumber,
                                                     clickCount: click, pressure: type == down ? 1 : 0) else {
                    return AgentTapResponse(ok: false, error: "could not make a mouse event")
                }
                events.append(event)
            }
        }
        Modifiers.hold(modifiers, in: window)
        events.forEach { NSApp.postEvent($0, atStart: false) }
        Modifiers.release(modifiers, in: window)
        let method = (right ? "right click" : clicks == 2 ? "double click" : clicks == 3 ? "triple click" : "click")
        return AgentTapResponse(ok: true, method: method, hit: described, switchOn: switchOn)
    }

    /// On or off for the switch or checkbox a hit lands in (SwiftUI's Toggle shows an NSSwitch
    /// or an NSButton), nil when it is not in one.
    static func switchState(_ hit: NSView) -> Bool? {
        var v: NSView? = hit
        for _ in 0..<4 {
            guard let current = v else { break }
            if let s = current as? NSSwitch { return s.state == .on }
            if let b = current as? NSButton {
                let roles = [b.accessibilityRole(), b.cell?.accessibilityRole()].compactMap { $0?.rawValue }
                if roles.contains(where: { ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXToggle"].contains($0) }) { return b.state == .on }
            }
            v = current.superview
        }
        return nil
    }

    /// On or off for a switch or checkbox only accessibility knows of (SwiftUI draws its
    /// checkbox toggle itself): the deepest element at the point with that role.
    static func accessibilitySwitchState(in window: NSWindow, at point: NSPoint) -> Bool? {
        let screenPoint = window.convertPoint(toScreen: point)
        let flipped = NSPoint(x: screenPoint.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screenPoint.y)
        let roles: Set<String> = ["AXCheckBox", "AXSwitch", "AXToggle"]
        for element in pressable(in: window, at: flipped).prefix(12) {
            guard let role = element.accessibilityRole()?.rawValue, roles.contains(role) else { continue }
            switch element.accessibilityValue() {
            case let n as NSNumber: return n.intValue != 0
            case let b as Bool: return b
            case let s as String: return s == "1" || s.lowercased() == "on"
            default: continue
            }
        }
        return nil
    }

    /// The accessibility elements whose frame holds the point, the deepest first.
    static func pressable(in window: NSWindow, at point: NSPoint) -> [NSAccessibilityProtocol] {
        var found: [NSAccessibilityProtocol] = []
        func visit(_ element: Any, depth: Int) {
            guard depth < 60, let e = element as? NSAccessibilityProtocol else { return }
            let frame = e.accessibilityFrame()
            if frame.width > 0, !frame.contains(point), depth > 1 { return }
            found.append(e)
            for child in e.accessibilityChildren() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(window, depth: 0)
        return found.reversed()
    }

    static func describe(_ view: NSView) -> String {
        var s = String(describing: type(of: view))
        let id = view.accessibilityIdentifier()
        if !id.isEmpty { s += " #\(id)" }
        if let label = view.accessibilityLabel(), !label.isEmpty { s += " \"\(label)\"" }
        return s
    }
}

/// Lets apvt's clicks through to views of a window that is not key, or an app not active: `acceptsFirstMouse(for:)` of
/// the view's class answers yes to them, and what it always did to a person's clicks.
@MainActor
private enum FirstMouse {
    /// What apvt's mouse events are told from others by, for 5 s after a tap: AppKit keeps only
    /// 16 bits of it, so a person's click may come to the same number one day.
    nonisolated static let eventNumber = 0x4156
    nonisolated(unsafe) private static var deadline: TimeInterval = 0
    private static var classes = Set<ObjectIdentifier>()

    static func accept(for view: NSView) {
        deadline = ProcessInfo.processInfo.systemUptime + 5
        guard let cls = object_getClass(view), classes.insert(ObjectIdentifier(cls)).inserted else { return }
        let selector = #selector(NSView.acceptsFirstMouse(for:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, NSEvent?) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Function.self)
        let replacement: @convention(block) (AnyObject, NSEvent?) -> Bool = { view, event in
            if let event, event.eventNumber == eventNumber, ProcessInfo.processInfo.systemUptime < deadline { return true }
            return original(view, selector, event)
        }
        // On this class alone, also when it inherits the method.
        class_replaceMethod(cls, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
    }
}
