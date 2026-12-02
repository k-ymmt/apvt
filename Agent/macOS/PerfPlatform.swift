import AppKit
import QuartzCore

/// The frame clock for `apvt perf`: the display link of the key (or frontmost) window's
/// display. nil without a visible window: no frames are recorded then.
enum PerfPlatform {
    @MainActor static func displayLink(target: AnyObject, selector: Selector) -> CADisplayLink? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible }
        return window?.contentView?.displayLink(target: target, selector: selector)
    }
}
