import AppKit
import Foundation

/// What only macOS needs watched.
enum PlatformMonitors {
    static func install() {
        CaughtExceptions.install()
    }
}

/// AppKit catches an exception raised on the main thread (in an action, a SwiftUI button, a
/// layout pass), logs it and goes on, so the app does not crash and is left half-way through
/// whatever it was doing. Those are recorded as error lines of `apvt logs`.
private enum CaughtExceptions {
    static func install() {
        let selector = #selector(NSApplication.reportException(_:))
        guard let method = class_getInstanceMethod(NSApplication.self, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, NSException) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (AnyObject, NSException) -> Void = { app, exception in
            let frames = exception.callStackReturnAddresses.map { UInt(truncating: $0) }
            let exe = Bundle.main.executableURL?.lastPathComponent ?? ""
            let symbols = Stack.symbolize(frames)
            let place = symbols.first { $0.hasPrefix(exe + "`") || $0.hasPrefix(exe + ".debug.dylib`") }
            let text = "exception \(exception.name.rawValue): \(exception.reason ?? "")\(place.map { " in \($0)" } ?? "") (AppKit caught it; the app went on)"
            LogMonitor.note(level: "error", text)
            CrashMonitor.event("caught", text)
            original(app, selector, exception)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}
