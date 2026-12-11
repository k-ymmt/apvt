import Foundation
import UIKit

/// `apvt tap`: a tap at a point of the screen, delivered as UIKit delivers a finger's: a UITouch
/// and a touches UIEvent (backed by an IOHIDEvent, as gesture recognizers expect) sent through
/// `UIApplication.sendEvent`, began then ended. SwiftUI buttons, navigation links, list rows,
/// gesture recognizers and UIKit controls all see a real tap.
///
/// The touch is built with UIKit's private setters, the way UI test frameworks do. Where one is
/// missing (a future iOS), the agent falls back to what public API can do: a UIControl's
/// actions, a table or collection view's selection, or accessibility activation.
@MainActor
enum Tapper {
    static func tap(_ request: AgentRequest) -> AgentTapResponse {
        guard let x = request.x, let y = request.y else { return AgentTapResponse(ok: false, error: "tap: no point") }
        let screenPoint = CGPoint(x: x, y: y)
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.frame.contains(screenPoint) }
            .sorted { $0.windowLevel > $1.windowLevel }
        for window in windows {
            let point = CGPoint(x: x - window.frame.minX, y: y - window.frame.minY)
            guard let hit = window.hitTest(point, with: nil) else { continue }
            let target = describe(hit)
            if request.method == "state" {
                return AgentTapResponse(ok: true, method: "state", hit: target, switchOn: switchState(at: point, screenPoint: screenPoint, in: window))
            }
            // A switch (UISwitch, or the one a SwiftUI Toggle shows) is touched on the switch; if
            // that does not flip it, it is flipped as VoiceOver would, then through its own API.
            if request.method == "switch", let result = flipSwitch(at: point, screenPoint: screenPoint, in: window, hit: hit) {
                return result
            }
            // A SwiftUI control takes taps through gesture containers a synthesized
            // touch does not reach: it is pressed through accessibility, as VoiceOver would.
            if request.method == "activate", let element = accessibilityElement(at: screenPoint, in: window), element.accessibilityActivate() {
                return AgentTapResponse(ok: true, method: "accessibility activation", hit: target)
            }
            // A SwiftUI tap gesture only sees touches that come the way the hardware's do.
            if request.method == "gesture", HID.tap(at: screenPoint, in: window, clicks: max(1, min(request.clicks ?? 1, 3))) {
                return AgentTapResponse(ok: true, method: (request.clicks ?? 1) == 2 ? "double HID touch event" : "HID touch event", hit: target)
            }
            // A text field takes the focus directly. In an app that has not shown the keyboard yet,
            // a synthesized touch gives the field focus, blocks the app for about 15 s while the
            // keyboard comes up, and leaves no field focused (iOS 27.2 simulator); a real tap
            // does not, and focus is all a tap on a field is for. If the field will not take it,
            // the touch is tried.
            if request.method != "touch", let field = editable(hit) {
                // In a list the first keyboard's arrival can take the focus away again: ask again.
                for _ in 0..<3 {
                    if !field.isFirstResponder { _ = field.becomeFirstResponder() }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                    if field.isFirstResponder {
                        FocusKeeper.keep(field)
                        return AgentTapResponse(ok: true, method: "focus", hit: target)
                    }
                }
            }
            if request.method != "fallback", let touch = Touch(window: window, point: point, view: hit) {
                // Modifier keys are held on the hardware keyboard around the touch, as a person
                // holds ⌘ while tapping: UIKit gives the touch event and gesture recognizers
                // the modifier flags of the keyboard.
                let modifiers = (request.modifiers ?? []).compactMap(KeyCombo.Modifier.init(rawValue:))
                if !modifiers.isEmpty, !Keyboard.hold(modifiers) {
                    return AgentTapResponse(ok: false, error: "this iOS has no hardware keyboard the agent can drive (UIApplication _hardwareKeyboard: / handleKeyUIEvent:), so modifier keys cannot be held during a tap", hit: target)
                }
                let clicks = max(1, min(request.clicks ?? 1, 3))
                touch.send()
                for count in stride(from: 2, through: clicks, by: 1) {
                    Touch(window: window, point: point, view: hit, tapCount: count)?.send()
                }
                if !modifiers.isEmpty { Keyboard.release(modifiers) }
                return AgentTapResponse(ok: true, method: clicks == 2 ? "double touch" : clicks == 3 ? "triple touch" : "touch", hit: target)
            }
            if let method = fallback(hit: hit, window: window, point: point) {
                return AgentTapResponse(ok: true, method: method, hit: target)
            }
            return AgentTapResponse(ok: false, error: "nothing at (\(Int(x)),\(Int(y))) reacts to a tap without a synthesized touch", hit: target)
        }
        return AgentTapResponse(ok: false, error: "no window of the app is at (\(Int(x)),\(Int(y)))")
    }

    /// The visible, enabled UISwitch whose frame holds the point (window coordinates).
    static func uiSwitch(at point: CGPoint, in window: UIWindow) -> UISwitch? {
        var found: UISwitch?
        func visit(_ view: UIView) {
            if view.isHidden || view.alpha < 0.01 { return }
            if let s = view as? UISwitch, s.isEnabled, s.convert(s.bounds, to: window).insetBy(dx: -4, dy: -4).contains(point) { found = s }
            for sub in view.subviews { visit(sub) }
        }
        visit(window)
        return found
    }

    /// On or off for an accessibility value: a switch's is "1" / "0".
    static func isOn(_ element: NSObject) -> Bool? {
        switch element.accessibilityValue?.lowercased() {
        case "1", "on": return true
        case "0", "off": return false
        default: return nil
        }
    }

    static func switchState(at point: CGPoint, screenPoint: CGPoint, in window: UIWindow) -> Bool? {
        if let s = uiSwitch(at: point, in: window) { return s.isOn }
        return accessibilityElement(at: screenPoint, in: window).flatMap(isOn)
    }

    /// Flips the switch at the point as a finger would (a touch on the switch), then, if it
    /// did not flip, as VoiceOver would, then through UISwitch's own API.
    static func flipSwitch(at point: CGPoint, screenPoint: CGPoint, in window: UIWindow, hit: UIView) -> AgentTapResponse? {
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }
        if let toggle = uiSwitch(at: point, in: window) {
            let before = toggle.isOn
            var method = "touch"
            if let touch = Touch(window: window, point: point, view: hit) { touch.send() }
            if toggle.isOn == before {
                method = "accessibility activation"
                _ = toggle.accessibilityActivate()
                settle()
            }
            if toggle.isOn == before {
                method = "sendActions"
                toggle.setOn(!before, animated: true)
                toggle.sendActions(for: .valueChanged)
                settle()
            }
            return AgentTapResponse(ok: true, method: method, hit: describe(toggle), switchOn: before)
        }
        if let element = accessibilityElement(at: screenPoint, in: window), let before = isOn(element), element.accessibilityActivate() {
            settle()
            return AgentTapResponse(ok: true, method: "accessibility activation", hit: String(describing: type(of: element)), switchOn: before)
        }
        return nil
    }

    /// The text field or editable text view a hit lands in.
    static func editable(_ hit: UIView) -> UIView? {
        if let field = ancestor(hit, UITextField.self), field.isEnabled { return field }
        if let text = ancestor(hit, UITextView.self), text.isEditable { return text }
        return nil
    }

    static func describe(_ view: UIView) -> String {
        var s = String(describing: type(of: view))
        if let id = view.accessibilityIdentifier, !id.isEmpty { s += " #\(id)" }
        if let label = view.accessibilityLabel, !label.isEmpty { s += " \"\(label)\"" }
        return s
    }

    private static func ancestor<T: UIView>(_ view: UIView, _ type: T.Type) -> T? {
        var v: UIView? = view
        while let current = v {
            if let match = current as? T { return match }
            v = current.superview
        }
        return nil
    }

    /// The deepest accessibility element whose frame holds the point (screen coordinates):
    /// SwiftUI's elements are not views, they hang off the hosting view.
    static func accessibilityElement(at point: CGPoint, in root: UIView) -> NSObject? {
        var best: (NSObject, CGFloat)?
        func visit(_ object: NSObject, depth: Int) {
            guard depth < 40 else { return }
            var children: [NSObject] = []
            if let view = object as? UIView {
                if view.isHidden || view.alpha < 0.01 { return }
                children = view.subviews
            }
            if let elements = object.accessibilityElements as? [NSObject] {
                children += elements
            } else {
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for i in 0..<min(count, 500) { if let e = object.accessibilityElement(at: i) as? NSObject { children.append(e) } }
                }
            }
            if object.isAccessibilityElement {
                let frame = object.accessibilityFrame
                if frame.contains(point) {
                    let area = frame.width * frame.height
                    if best == nil || area <= best!.1 { best = (object, area) }
                }
            }
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return best?.0
    }

    /// Public API only.
    private static func fallback(hit: UIView, window: UIWindow, point: CGPoint) -> String? {
        if let control = ancestor(hit, UIControl.self), control.isEnabled {
            if let toggle = control as? UISwitch {
                toggle.setOn(!toggle.isOn, animated: true)
                toggle.sendActions(for: .valueChanged)
            } else if control is UITextField {
                control.becomeFirstResponder()
            } else {
                control.sendActions(for: .touchUpInside)
            }
            return "sendActions"
        }
        let screen = CGPoint(x: point.x + window.frame.minX, y: point.y + window.frame.minY)
        // A SwiftUI button in a list row: selecting the row does not press one with its own style.
        if let row = ancestor(hit, UICollectionViewCell.self) ?? ancestor(hit, UITableViewCell.self),
           let element = accessibilityElement(at: screen, in: row), !(element is UIView), element.accessibilityTraits.contains(.button),
           element.accessibilityActivate() { return "accessibility activation" }
        if let cell = ancestor(hit, UITableViewCell.self), let table = ancestor(cell, UITableView.self), let path = table.indexPath(for: cell) {
            table.selectRow(at: path, animated: false, scrollPosition: .none)
            table.delegate?.tableView?(table, didSelectRowAt: path)
            return "table selection"
        }
        if let cell = ancestor(hit, UICollectionViewCell.self), let collection = ancestor(cell, UICollectionView.self),
           let path = collection.indexPath(for: cell) {
            collection.selectItem(at: path, animated: false, scrollPosition: [])
            collection.delegate?.collectionView?(collection, didSelectItemAt: path)
            return "collection selection"
        }
        if let element = accessibilityElement(at: screen, in: window), element.accessibilityActivate() { return "accessibility activation" }
        var v: UIView? = hit
        while let current = v {
            if current.accessibilityActivate() { return "accessibility activation" }
            v = current.superview
        }
        return nil
    }
}

/// One finger: a UITouch and the touches event that carries it.
@MainActor
private final class Touch {
    let touch: UITouch
    let window: UIWindow
    let point: CGPoint

    init?(window: UIWindow, point: CGPoint, view: UIView, tapCount: Int = 1) {
        guard HID.available,
              Private.responds(UITouch.self, ["setWindow:", "setView:", "_setLocationInWindow:resetPrevious:", "setPhase:", "setTimestamp:", "_setHidEvent:"]),
              Private.responds(UIApplication.self, ["_touchesEvent"]),
              let touchesEvent = NSClassFromString("UITouchesEvent"),
              Private.responds(touchesEvent, ["_clearTouches", "_setHIDEvent:", "_addTouch:forDelayedDelivery:"]) else { return nil }
        self.window = window
        self.point = point
        touch = UITouch()
        Private.call(touch, "setWindow:", window)
        Private.call(touch, "setView:", view)
        Private.callPointBool(touch, "_setLocationInWindow:resetPrevious:", point, true)
        Private.callInt(touch, "setTapCount:", tapCount)
        // The finger of the HID event: UIKit's gesture environment pairs touches with it.
        Private.callInt(touch, "_setPathIndex:", HID.fingerIndex)
        Private.callInt(touch, "_setPathIdentity:", HID.fingerIdentity)
        Private.callInt(touch, "_setSenderID:", Int(bitPattern: UInt(HID.senderID)))
        Private.callInt(touch, "_setType:", 0)
        Private.callBool(touch, "setIsTap:", true)
        Private.callBool(touch, "_setIsFirstTouchForView:", tapCount == 1)
        Private.call(touch, "setGestureView:", view)
    }

    func send() {
        deliver(.began)
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        deliver(.ended)
        // Let the action run (and SwiftUI update) before the agent answers.
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    }

    private func deliver(_ phase: UITouch.Phase) {
        Private.callInt(touch, "setPhase:", phase.rawValue)
        Private.callDouble(touch, "setTimestamp:", ProcessInfo.processInfo.systemUptime)
        guard let hid = HID.event(at: CGPoint(x: point.x + window.frame.minX, y: point.y + window.frame.minY), touching: phase != .ended) else { return }
        Private.callPointer(touch, "_setHidEvent:", hid)
        guard let event = UIApplication.shared.perform(NSSelectorFromString("_touchesEvent"))?.takeUnretainedValue() as? UIEvent else { return }
        Private.call(event, "_clearTouches", nil)
        Private.callPointer(event, "_setHIDEvent:", hid)
        Private.callObjectBool(event, "_addTouch:forDelayedDelivery:", touch, false)
        UIApplication.shared.sendEvent(event)
    }
}

/// IOKit's digitizer events, looked up at run time.
private enum HID {
    typealias CreateDigitizer = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32,
                                                Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> UnsafeMutableRawPointer?
    typealias CreateFinger = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32,
                                             Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> UnsafeMutableRawPointer?
    typealias Append = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
    typealias SetInteger = @convention(c) (UnsafeMutableRawPointer, UInt32, Int) -> Void
    typealias SetSender = @convention(c) (UnsafeMutableRawPointer, UInt64) -> Void
    static let senderID: UInt64 = 0x0000_0001_2345_6789
    static let fingerIndex = 1
    static let fingerIdentity = 2

    nonisolated(unsafe) static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    nonisolated(unsafe) static let createDigitizer = symbol("IOHIDEventCreateDigitizerEvent", CreateDigitizer.self)
    nonisolated(unsafe) static let createFinger = symbol("IOHIDEventCreateDigitizerFingerEvent", CreateFinger.self)
    nonisolated(unsafe) static let append = symbol("IOHIDEventAppendEvent", Append.self)
    nonisolated(unsafe) static let setInteger = symbol("IOHIDEventSetIntegerValue", SetInteger.self)
    nonisolated(unsafe) static let setSender = symbol("IOHIDEventSetSenderID", SetSender.self)

    static var available: Bool { createDigitizer != nil && createFinger != nil && append != nil }

    static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let s = dlsym(handle ?? UnsafeMutableRawPointer(bitPattern: -2), name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(s, to: type)
    }

    typealias SetDigitizerInfo = @convention(c) (UnsafeMutableRawPointer, UInt32, Bool, Bool, CFString?, Double, Float) -> Void
    typealias ContextID = @convention(c) (AnyObject, Selector) -> UInt32

    /// Puts a tap where UIKit takes the hardware's events from (`_enqueueHIDEvent:`), addressed to
    /// the window's render context: UIKit then finds the view, makes the touch and runs the
    /// gestures itself. false: this iOS lacks what it needs, and nothing was sent.
    @MainActor static func tap(at point: CGPoint, in window: UIWindow, clicks: Int) -> Bool {
        let enqueue = "_enqueueHIDEvent:", contextID = NSSelectorFromString("_contextId")
        let backBoard = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW)
        guard available, let backBoard, let function = dlsym(backBoard, "BKSHIDEventSetDigitizerInfo"),
              Private.responds(UIApplication.self, [enqueue]),
              let method = class_getInstanceMethod(type(of: window), contextID) else { return false }
        let context = unsafeBitCast(method_getImplementation(method), to: ContextID.self)(window, contextID)
        guard context != 0, let down = event(at: point, touching: true) else { return false }
        func send(_ event: UnsafeMutableRawPointer, then seconds: Double) {
            unsafeBitCast(function, to: SetDigitizerInfo.self)(event, context, false, false, nil, 0, 0)
            Private.callPointer(UIApplication.shared, enqueue, event)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        for click in 1...clicks {
            guard let press = click == 1 ? down : event(at: point, touching: true) else { return true }
            send(press, then: 0.06)
            // The finger never stays down: without an event to lift it there is none to press it.
            if let up = event(at: point, touching: false) { send(up, then: click < clicks ? 0.06 : 0.3) }
        }
        return true
    }

    /// A hand event holding one finger at `point` (window coordinates of the screen).
    static func event(at point: CGPoint, touching: Bool) -> UnsafeMutableRawPointer? {
        guard let createDigitizer, let createFinger, let append else { return nil }
        let time = mach_absolute_time()
        let range: UInt32 = 0x1, touch: UInt32 = 0x2
        let handType: UInt32 = 3
        guard let hand = createDigitizer(kCFAllocatorDefault, time, handType, 0, 0, touch, 0, 0, 0, 0, 0, 0, false, touching, 0),
              let finger = createFinger(kCFAllocatorDefault, time, UInt32(fingerIndex), UInt32(fingerIdentity), range | touch, Double(point.x), Double(point.y), 0, 0, 0, touching, touching, 0) else { return nil }
        // kIOHIDEventFieldDigitizerIsDisplayIntegrated: a touch screen, not a trackpad.
        setInteger?(hand, 0x000B_0019, 1)
        setSender?(hand, senderID)
        append(hand, finger, 0)
        return hand
    }
}

/// Calls to UIKit's private methods by selector, with the argument types they take.
enum Private {
    static func responds(_ cls: AnyClass, _ selectors: [String]) -> Bool {
        selectors.allSatisfy { class_getInstanceMethod(cls, NSSelectorFromString($0)) != nil }
    }

    private static func imp(_ object: AnyObject, _ name: String) -> (IMP, Selector)? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return nil }
        return (method_getImplementation(method), selector)
    }

    static func call(_ object: AnyObject, _ name: String, _ argument: AnyObject?) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, argument)
    }

    static func callBool(_ object: AnyObject, _ name: String, _ value: Bool) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, value)
    }

    static func callInt(_ object: AnyObject, _ name: String, _ value: Int) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, value)
    }

    static func callDouble(_ object: AnyObject, _ name: String, _ value: Double) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, Double) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, value)
    }

    static func callPointer(_ object: AnyObject, _ name: String, _ value: UnsafeMutableRawPointer) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, value)
    }

    static func callPointBool(_ object: AnyObject, _ name: String, _ point: CGPoint, _ flag: Bool) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, point, flag)
    }

    static func callPointerObject(_ object: AnyObject, _ name: String, _ pointer: UnsafeMutableRawPointer, _ argument: AnyObject?) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer, AnyObject?) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, pointer, argument)
    }

    static func callPointerPointer(_ object: AnyObject, _ name: String, _ pointer: UnsafeMutableRawPointer, _ other: UnsafeMutableRawPointer?) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, pointer, other)
    }

    static func callObjectBool(_ object: AnyObject, _ name: String, _ argument: AnyObject, _ flag: Bool) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, argument, flag)
    }
}
