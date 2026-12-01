import Foundation

/// What only iOS needs watched: nothing beyond the shared monitors (UIKit lets an exception
/// crash the app, and CrashMonitor records it).
enum PlatformMonitors {
    static func install() {}
}
