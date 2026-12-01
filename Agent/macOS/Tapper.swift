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
        if request.method == "fallback" {
            var control = hit
            while let v = control, !(v is NSControl) { control = v.superview }
            if let control = control as? NSControl, !(control is NSTableView), control.isEnabled {
                control.performClick(nil)
                return AgentTapResponse(ok: true, method: "performClick", hit: described)
            }
            let screenPoint = window.convertPoint(toScreen: point)
            // Accessibility frames are in screen points from the top-left of the main screen.
            let flipped = NSPoint(x: screenPoint.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screenPoint.y)
            for candidate in pressable(in: window, at: flipped) where candidate.accessibilityPerformPress() {
                return AgentTapResponse(ok: true, method: "accessibilityPerformPress", hit: described)
            }
            let count = pressable(in: window, at: flipped).count
            return AgentTapResponse(ok: false, error: "nothing at (\(Int(x)),\(Int(y))) can be pressed through accessibility (\(count) elements there); tap without --fallback clicks it", hit: described)
        }
        let time = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time + offset,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                return AgentTapResponse(ok: false, error: "could not make a mouse event")
            }
            NSApp.postEvent(event, atStart: false)
        }
        return AgentTapResponse(ok: true, method: "click", hit: described)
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
