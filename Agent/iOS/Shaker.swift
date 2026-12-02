import Foundation
import UIKit

/// `apvt shake` in the app. The shake itself normally comes from the host (`simctl notify_post
/// … com.apple.UIKit.SimulatorShake`, what Device › Shake does); the agent only watches it:
/// - `observe` (its method says `first responder` or `window`): finds where UIKit sends motion events (the key window's first responder, else
///   the window) and the responders up that chain whose class overrides `motionBegan` /
///   `motionEnded`, and wraps those methods so each call is recorded and then runs as before.
///   Nothing is wrapped before the first `apvt shake`.
/// - `result`: the calls recorded since `observe`, and where a shake would go now.
/// - `direct`: sends the shake from here: UIKit's motion event, set to a shake, given to the
///   target's `motionBegan` and then `motionEnded`, as UIKit does. (KIF's `_sendMotionBegan:`
///   is gone from UIApplication in iOS 27.)
@MainActor
enum Shaker {
    private static let shake = UIEvent.EventSubtype.motionShake.rawValue
    nonisolated(unsafe) private static var delivered: [AgentShakeResponse.Delivery] = []
    private static var wrapped: Set<String> = []

    static func handle(_ request: AgentRequest) -> AgentShakeResponse {
        switch request.method {
        case "observe":
            delivered = []
            guard let target = target() else { return AgentShakeResponse(ok: false, error: "the app has no key window") }
            let chain = chain(from: target)
            var handlers: [AgentShakeResponse.Handler] = []
            for responder in chain {
                for name in ["motionBegan:withEvent:", "motionEnded:withEvent:"] {
                    guard let (owner, method) = override(of: name, in: type(of: responder)) else { continue }
                    let handler = AgentShakeResponse.Handler(responder: describe(responder), implementedBy: NSStringFromClass(owner),
                                                             image: image(of: method_getImplementation(method)))
                    if !handlers.contains(handler) { handlers.append(handler) }
                    wrap(method, of: owner, name: name)
                }
            }
            return AgentShakeResponse(ok: true, method: target is UIWindow ? "window" : "first responder", target: describe(target),
                                      chain: chain.map(describe), handlers: handlers)
        case "result":
            return AgentShakeResponse(ok: true, method: "result", target: target().map(describe), delivered: delivered)
        case "direct":
            guard let target = target() else { return AgentShakeResponse(ok: false, error: "the app has no key window") }
            let app = UIApplication.shared
            let event = app.responds(to: NSSelectorFromString("_motionEvent"))
                ? app.perform(NSSelectorFromString("_motionEvent"))?.takeUnretainedValue() as? UIEvent : nil
            if let event, event.responds(to: NSSelectorFromString("_setSubtype:")) {
                Private.callInt(event, "_setSubtype:", shake)
            }
            // Began now, ended in a later turn of the main loop, as a real shake comes.
            target.motionBegan(.motionShake, with: event)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                MainActor.assumeIsolated { target.motionEnded(.motionShake, with: event) }
            }
            return AgentShakeResponse(ok: true, method: "motion event to the first responder", target: describe(target))
        default:
            return AgentShakeResponse(ok: false, error: "shake: unknown method \(request.method ?? "nil") (observe, result, direct)")
        }
    }

    /// Where UIKit sends a motion event: the motion key window's first responder, else that window.
    private static func target() -> UIResponder? {
        let app = UIApplication.shared
        var window: UIWindow?
        if app.responds(to: NSSelectorFromString("_motionKeyWindow")) {
            window = app.perform(NSSelectorFromString("_motionKeyWindow"))?.takeUnretainedValue() as? UIWindow
        }
        if window == nil {
            let windows = app.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            window = windows.first(where: \.isKeyWindow) ?? windows.first
        }
        guard let window else { return nil }
        return firstResponder() ?? window
    }

    /// The first responder, found the way UIKit finds the target of an action sent to nil: an
    /// action every responder has (added once, under the agent's own name) is sent to nil.
    private static func firstResponder() -> UIResponder? {
        let selector = NSSelectorFromString("apvt_captureFirstResponder:")
        if !UIResponder.instancesRespond(to: selector) {
            let block: @convention(block) (UIResponder, AnyObject?) -> Void = { responder, _ in captured = responder }
            class_addMethod(UIResponder.self, selector, imp_implementationWithBlock(block), "v@:@")
        }
        captured = nil
        UIApplication.shared.sendAction(selector, to: nil, from: nil, for: nil)
        defer { captured = nil }
        return captured
    }

    nonisolated(unsafe) private static var captured: UIResponder?

    private static func chain(from responder: UIResponder) -> [UIResponder] {
        var chain: [UIResponder] = []
        var current: UIResponder? = responder
        while let r = current, chain.count < 64 {
            chain.append(r)
            current = r.next
        }
        return chain
    }

    /// The class that implements `name` for `cls`, unless that is UIResponder's own (which
    /// passes the event to the next responder).
    private static func override(of name: String, in cls: AnyClass) -> (AnyClass, Method)? {
        let selector = NSSelectorFromString(name)
        var current: AnyClass? = cls
        while let c = current, c != UIResponder.self {
            var count: UInt32 = 0
            if let list = class_copyMethodList(c, &count) {
                defer { free(list) }
                for i in 0..<Int(count) where method_getName(list[i]) == selector { return (c, list[i]) }
            }
            current = class_getSuperclass(c)
        }
        return nil
    }

    /// Records each call, then runs the method as it was.
    private static func wrap(_ method: Method, of owner: AnyClass, name: String) {
        let key = "\(NSStringFromClass(owner)) \(name)"
        guard !wrapped.contains(key) else { return }
        wrapped.insert(key)
        let selector = NSSelectorFromString(name)
        let original = method_getImplementation(method)
        let ownerName = NSStringFromClass(owner)
        let imageName = image(of: original)
        let phase = name.hasPrefix("motionBegan") ? "began" : "ended"
        typealias Motion = @convention(c) (AnyObject, Selector, Int, UIEvent?) -> Void
        let call = unsafeBitCast(original, to: Motion.self)
        let block: @convention(block) (AnyObject, Int, UIEvent?) -> Void = { object, motion, event in
            if motion == shake {
                let responder = (object as? UIResponder).map { r in MainActor.assumeIsolated { describe(r) } } ?? String(describing: type(of: object))
                delivered.append(.init(phase: phase, responder: responder, implementedBy: ownerName, image: imageName))
            }
            call(object, selector, motion, event)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func image(of imp: IMP) -> String {
        var info = Dl_info()
        guard dladdr(unsafeBitCast(imp, to: UnsafeRawPointer.self), &info) != 0, let name = info.dli_fname else { return "?" }
        return String(cString: name)
    }

    private static func describe(_ responder: UIResponder) -> String {
        if let view = responder as? UIView { return Typer.describe(view) }
        return String(describing: type(of: responder))
    }
}
