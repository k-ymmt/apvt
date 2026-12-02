import QuartzCore
import UIKit

/// The frame clock for `apvt perf`: the screen's display link.
enum PerfPlatform {
    @MainActor static func displayLink(target: AnyObject, selector: Selector) -> CADisplayLink? {
        CADisplayLink(target: target, selector: selector)
    }
}
