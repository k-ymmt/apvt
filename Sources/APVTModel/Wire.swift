import Foundation

/// The host ↔ agent protocol: one JSON line in, one JSON line out, per unix-socket connection.
public enum AgentWire {
    public static let version = 1

    /// `/tmp/apvt-<uid>/`. A simulator process shares the host's filesystem and user, so the
    /// host connects to the same path. Kept short: `sun_path` holds 104 bytes.
    public static func directory(uid: UInt32) -> String { "/tmp/apvt-\(uid)" }
    public static func socketPath(uid: UInt32, pid: Int32) -> String { "\(directory(uid: uid))/\(pid).sock" }
    /// The agent announces itself here so the host can find an app by bundle id.
    public static func announcementPath(uid: UInt32, pid: Int32) -> String { "\(directory(uid: uid))/\(pid).json" }

    /// A sandboxed macOS app may not bind a socket outside its container, but with the host's
    /// sandbox extension token it may create named pipes here: requests arrive on `.in`,
    /// answers leave on `.out`. One JSON line each way; an answer is preceded by a line holding
    /// the request's `id`, so an answer nobody waited for is never taken for the next one.
    public static func pipeInPath(uid: UInt32, pid: Int32) -> String { "\(directory(uid: uid))/\(pid).in" }
    public static func pipeOutPath(uid: UInt32, pid: Int32) -> String { "\(directory(uid: uid))/\(pid).out" }
    /// Hosts take this lock around a request so two of them never interleave on the pipes.
    public static func pipeLockPath(uid: UInt32, pid: Int32) -> String { "\(directory(uid: uid))/\(pid).lock" }

    public static let transportSocket = "socket"
    public static let transportPipe = "pipe"

    /// Environment the agent reads.
    public static let swiftUIDebugVariable = "SWIFTUI_VIEW_DEBUG"
    public static let agentPathVariable = "APVT_AGENT_PATH"
    /// A sandbox extension token for `directory(uid:)`, issued by the host (macOS, App Sandbox).
    public static let sandboxTokenVariable = "APVT_SANDBOX_TOKEN"

    /// `net` and `logs` payloads and answers: dates to the millisecond (ISO 8601 drops them).
    public static func runtimeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    public static func runtimeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }
}

public struct AgentRequest: Codable, Sendable {
    /// `ping`, `snapshot`, `swiftui-raw`, `methods`, `type`, `screenshot`, `net`, `logs`, `perf`.
    public var cmd: String
    /// Echoed before the answer on the pipe transport.
    public var id: String?
    /// macOS: the window `snapshot`, `screenshot`, `swiftui-raw` and `type` are about — its
    /// number or (part of) its title. nil: the key window.
    public var window: String?
    /// For `methods`: a class name and an optional substring.
    public var className: String?
    public var match: String?
    /// For `type`: the text, whether it replaces the field's text, and whether Return follows.
    public var text: String?
    public var replace: Bool?
    public var submit: Bool?
    /// For `net`, `logs` and `perf`: a `NetCommand` / `LogsCommand` / `PerfCommand` as JSON text.
    public var payload: String?
    /// For `tap`: the point, in the snapshot's coordinates (the screen; macOS: the window).
    public var x: Double?
    public var y: Double?
    /// For `tap`: `fallback` skips the synthesized touch / click; `activate` presses through
    /// accessibility; `switch` flips the switch at the point; `state` only reports that switch.
    /// For `key`: `state` only reports what has keyboard focus; iOS `keycommand` skips the
    /// hardware-keyboard event and runs the matching key command (or text edit) directly.
    public var method: String?
    /// For `tap`: modifier keys held during the tap (`KeyCombo.Modifier` raw values), the
    /// clicks (2: a double click) and the mouse button (`right`; macOS).
    public var modifiers: [String]?
    public var clicks: Int?
    public var button: String?
    /// For `key`: one `KeyCombo` (`cmd+s`) as its description.
    public var key: String?

    public init(cmd: String, className: String? = nil, match: String? = nil,
                text: String? = nil, replace: Bool? = nil, submit: Bool? = nil, window: String? = nil, payload: String? = nil) {
        self.cmd = cmd
        self.payload = payload
        self.window = window
        self.className = className
        self.match = match
        self.text = text
        self.replace = replace
        self.submit = submit
    }
}

/// Written next to the socket when the agent starts.
public struct AgentAnnouncement: Codable, Sendable {
    public var wire: Int
    public var pid: Int32
    public var bundleId: String
    public var name: String
    /// `SIMULATOR_UDID` of the process, so the host can tell two simulators apart.
    public var deviceUDID: String?
    /// The unix socket; with the pipe transport, the request pipe (`AgentWire.pipeInPath`).
    public var socket: String
    /// `ios-simulator` (also when absent: agents from before macOS support) or `macos`.
    public var platform: String?
    /// `socket` (also when absent) or `pipe`.
    public var transport: String?
    /// The app bundle the process runs from (macOS: what `apvt launch` was given).
    public var bundlePath: String?
    /// Whether SwiftUI was told to record debug data before its first view graph.
    public var swiftUIDebug: Bool
    /// How the agent got in: `launchd` (apvt setup), `launch` (apvt launch), `env` (launch-env).
    public var loadedBy: String
    public var startedAt: Date

    public init(wire: Int, pid: Int32, bundleId: String, name: String, deviceUDID: String?,
                socket: String, platform: String? = nil, transport: String? = nil, bundlePath: String? = nil,
                swiftUIDebug: Bool, loadedBy: String, startedAt: Date) {
        self.wire = wire
        self.pid = pid
        self.bundleId = bundleId
        self.name = name
        self.deviceUDID = deviceUDID
        self.socket = socket
        self.platform = platform
        self.transport = transport
        self.bundlePath = bundlePath
        self.swiftUIDebug = swiftUIDebug
        self.loadedBy = loadedBy
        self.startedAt = startedAt
    }
}

public struct AgentPing: Codable, Sendable {
    public var ok: Bool
    public var announcement: AgentAnnouncement
}

public struct AgentSnapshotResponse: Codable, Sendable {
    public var ok: Bool
    public var snapshot: Snapshot
    /// Milliseconds spent collecting, for the curious and for performance work.
    public var elapsedMs: Int
}

/// The answer to `screenshot` (macOS): the window as the app itself renders it. No screen
/// recording permission is involved: a process may always capture its own windows.
public struct AgentScreenshotResponse: Codable, Sendable {
    public var ok: Bool
    public var pngBase64: String
    public var window: WindowInfo?

    public init(pngBase64: String, window: WindowInfo?) {
        self.ok = true
        self.pngBase64 = pngBase64
        self.window = window
    }
}

/// The answer to `tap`: how the tap was delivered and what was under the point.
public struct AgentTapResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    /// `touch` (a synthesized touch; also when an `activate` found nothing to press), `click` (macOS: mouse events), or a fallback:
    /// `sendActions`, `table selection`, `collection selection`, `accessibilityActivate`,
    /// `accessibilityPerformPress`.
    public var method: String?
    /// The view under the point.
    public var hit: String?
    /// The switch (toggle, checkbox) at the point: on or off before the tap, or now for a
    /// `state` request. nil: no switch there.
    public var switchOn: Bool?

    public init(ok: Bool, error: String? = nil, method: String? = nil, hit: String? = nil, switchOn: Bool? = nil) {
        self.ok = ok
        self.error = error
        self.method = method
        self.hit = hit
        self.switchOn = switchOn
    }
}

/// The answer to `key`: how the key was delivered and where it went.
public struct AgentKeyResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    /// macOS `key event`; iOS `hardware key event` (a keyboard HID event through UIKit's own
    /// path), or a fallback: `key command`, `text input`.
    public var method: String?
    /// What took the key, as far as the agent can tell before it is handled: `menu item "Save"
    /// (File)`, `key command "Save" ⌘S`, or the focused responder.
    public var receiver: String?
    /// What has keyboard focus (before the key; for a `state` request, now).
    public var focused: String?
    /// The focused text's value, when focus is in a text field or view (after the key on iOS).
    public var value: String?

    public init(ok: Bool, error: String? = nil, method: String? = nil, receiver: String? = nil, focused: String? = nil, value: String? = nil) {
        self.ok = ok
        self.error = error
        self.method = method
        self.receiver = receiver
        self.focused = focused
        self.value = value
    }
}

/// The answer to `shake` (iOS): `observe` (before the shake: where UIKit sends motion events
/// and which responders on that chain handle them), `direct` (the agent sent the shake itself),
/// and `result` (the motion calls the handlers really got since `observe`).
public struct AgentShakeResponse: Codable, Sendable {
    /// One `motionBegan` / `motionEnded` call a handler on the chain got.
    public struct Delivery: Codable, Sendable, Equatable {
        /// `began`, `ended`, `cancelled`.
        public var phase: String
        /// The responder that got it: `ShakeCounterController`, `UIWindow`.
        public var responder: String
        /// The class whose method ran (the override), and the binary it is in.
        public var implementedBy: String
        public var image: String

        public init(phase: String, responder: String, implementedBy: String, image: String) {
            self.phase = phase
            self.responder = responder
            self.implementedBy = implementedBy
            self.image = image
        }
    }

    /// A responder on the chain that overrides `motionBegan` or `motionEnded`.
    public struct Handler: Codable, Sendable, Equatable {
        public var responder: String
        public var implementedBy: String
        public var image: String

        public init(responder: String, implementedBy: String, image: String) {
            self.responder = responder
            self.implementedBy = implementedBy
            self.image = image
        }
    }

    public var ok: Bool
    public var error: String?
    /// `observe`: `first responder` or `window`, what the target is; `direct`: how it was sent.
    public var method: String?
    /// Where UIKit sends the motion event: the key window's first responder, else the window.
    public var target: String?
    /// The responder chain from the target up, each by its class.
    public var chain: [String]?
    public var handlers: [Handler]?
    public var delivered: [Delivery]?

    public init(ok: Bool, error: String? = nil, method: String? = nil, target: String? = nil, chain: [String]? = nil,
                handlers: [Handler]? = nil, delivered: [Delivery]? = nil) {
        self.ok = ok
        self.error = error
        self.method = method
        self.target = target
        self.chain = chain
        self.handlers = handlers
        self.delivered = delivered
    }
}

/// The answer to `type`: which responder got the text and its value afterwards.
public struct AgentTypeResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    /// `UITextField #new-task placeholder:"New task"`.
    public var focused: String?
    public var value: String?
    /// What has keyboard focus after typing (nil: nothing, e.g. after submit ended editing).
    public var focusedAfter: String?

    public init(ok: Bool, error: String? = nil, focused: String? = nil, value: String? = nil, focusedAfter: String? = nil) {
        self.ok = ok
        self.error = error
        self.focused = focused
        self.value = value
        self.focusedAfter = focusedAfter
    }
}

public struct AgentErrorResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String

    public init(error: String) {
        self.ok = false
        self.error = error
    }
}
