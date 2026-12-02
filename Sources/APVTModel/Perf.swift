import Foundation

// What the agent measures while a perf window is open (`apvt perf`): SwiftUI body evaluations
// from AttributeGraph's profiler, and the intervals between the frames the main run loop drew.
// The agent measures; the host aggregates and judges (`APVTCore/Perf.swift`).

/// What `perf` asks for, as the request's `payload`.
public struct PerfCommand: Codable, Sendable {
    /// `start` (a new window; an open one is thrown away), `stop` (close it and answer with
    /// what was measured), `status` (whether one is open).
    public var action: String

    public init(action: String) {
        self.action = action
    }
}

/// The interval before one frame.
public struct PerfFrame: Codable, Sendable, Equatable {
    /// Seconds from the window's start to this frame.
    public var t: Double
    /// Milliseconds since the frame before.
    public var ms: Double

    public init(t: Double, ms: Double) {
        self.t = t
        self.ms = ms
    }
}

/// One SwiftUI view (or view modifier) instance with a body, as AttributeGraph counts it.
/// No values of the app's data: only the type's name and, for a ForEach row, its number.
public struct PerfBody: Codable, Sendable, Equatable {
    /// The type inside `ViewBodyAccessor<…>` / `ModifierBodyAccessor<…>`, as AttributeGraph
    /// names it: `RowView`, `CardView<Text>` (no module).
    public var type: String
    /// A `ViewModifier`'s body, not a `View`'s.
    public var modifier: Bool
    /// `app`: the type is defined in the app bundle (its executable, debug dylib or
    /// frameworks); `swiftui`: SwiftUI's own; nil: another framework's, or not told.
    public var module: String?
    /// For a ForEach row: `index 3` (the number of an integer field of the row's view).
    public var hint: String?
    /// Times the body was evaluated in the window.
    public var updates: Int
    /// Times its result differed from the one before.
    public var changes: Int
    /// Milliseconds spent evaluating it, in all.
    public var ms: Double

    public init(type: String, modifier: Bool, module: String?, hint: String?, updates: Int, changes: Int, ms: Double) {
        self.type = type
        self.modifier = modifier
        self.module = module
        self.hint = hint
        self.updates = updates
        self.changes = changes
        self.ms = ms
    }
}

/// Every graph's own counts for the window.
public struct PerfGraphTotals: Codable, Sendable, Equatable {
    public var graphs: Int
    /// Attribute updates (all kinds: bodies, layout, display lists, …).
    public var updates: Int
    public var changes: Int
    public var ms: Double

    public init(graphs: Int, updates: Int, changes: Int, ms: Double) {
        self.graphs = graphs
        self.updates = updates
        self.changes = changes
        self.ms = ms
    }
}

/// The answer to `perf`.
public struct PerfResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    /// A window is open (after `start`, or `status` while measuring).
    public var running: Bool
    /// When the window opened.
    public var startedAt: Date?
    /// stop: the window's length in seconds.
    public var seconds: Double?
    /// stop: the intervals between frames (nil: no frame clock, e.g. no window on macOS).
    public var frames: [PerfFrame]?
    /// stop: the body instances AttributeGraph knows (also those not evaluated in the window).
    public var bodies: [PerfBody]?
    /// stop: when the agent itself held the main thread (snapshots for `--settle`, `inspect`):
    /// `t` is the end of each span, `ms` its length. The frames it delayed are not the app's.
    public var agentWork: [PerfFrame]?
    public var totals: PerfGraphTotals?
    /// stop: milliseconds spent writing and reading AttributeGraph's archive.
    public var archiveMs: Int?

    public init(running: Bool, startedAt: Date? = nil, error: String? = nil) {
        ok = error == nil
        self.error = error
        self.running = running
        self.startedAt = startedAt
    }
}
