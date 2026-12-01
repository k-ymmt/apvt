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
            if request.method != "fallback", let touch = Touch(window: window, point: point, view: hit) {
                touch.send()
                return AgentTapResponse(ok: true, method: "touch", hit: target)
            }
            if let method = fallback(hit: hit, window: window, point: point) {
                return AgentTapResponse(ok: true, method: method, hit: target)
            }
            return AgentTapResponse(ok: false, error: "nothing at (\(Int(x)),\(Int(y))) reacts to a tap without a synthesized touch", hit: target)
        }
        return AgentTapResponse(ok: false, error: "no window of the app is at (\(Int(x)),\(Int(y)))")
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
        var v: UIView? = hit
        while let current = v {
            if current.accessibilityActivate() { return "accessibilityActivate" }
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

    init?(window: UIWindow, point: CGPoint, view: UIView) {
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
        Private.callInt(touch, "setTapCount:", 1)
        Private.callBool(touch, "setIsTap:", true)
        Private.callBool(touch, "_setIsFirstTouchForView:", true)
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

    nonisolated(unsafe) static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    nonisolated(unsafe) static let createDigitizer = symbol("IOHIDEventCreateDigitizerEvent", CreateDigitizer.self)
    nonisolated(unsafe) static let createFinger = symbol("IOHIDEventCreateDigitizerFingerEvent", CreateFinger.self)
    nonisolated(unsafe) static let append = symbol("IOHIDEventAppendEvent", Append.self)
    nonisolated(unsafe) static let setInteger = symbol("IOHIDEventSetIntegerValue", SetInteger.self)

    static var available: Bool { createDigitizer != nil && createFinger != nil && append != nil }

    static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let s = dlsym(handle ?? UnsafeMutableRawPointer(bitPattern: -2), name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(s, to: type)
    }

    /// A hand event holding one finger at `point` (window coordinates of the screen).
    static func event(at point: CGPoint, touching: Bool) -> UnsafeMutableRawPointer? {
        guard let createDigitizer, let createFinger, let append else { return nil }
        let time = mach_absolute_time()
        let range: UInt32 = 0x1, touch: UInt32 = 0x2
        let handType: UInt32 = 3
        guard let hand = createDigitizer(kCFAllocatorDefault, time, handType, 0, 0, touch, 0, 0, 0, 0, 0, 0, false, touching, 0),
              let finger = createFinger(kCFAllocatorDefault, time, 1, 2, range | touch, Double(point.x), Double(point.y), 0, 0, 0, touching, touching, 0) else { return nil }
        // kIOHIDEventFieldDigitizerIsDisplayIntegrated: a touch screen, not a trackpad.
        setInteger?(hand, 0x000B_0019, 1)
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

    static func callObjectBool(_ object: AnyObject, _ name: String, _ argument: AnyObject, _ flag: Bool) {
        guard let (imp, sel) = imp(object, name) else { return }
        typealias F = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Void
        unsafeBitCast(imp, to: F.self)(object, sel, argument, flag)
    }
}
