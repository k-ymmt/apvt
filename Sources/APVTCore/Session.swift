import APVTModel
import Foundation

/// Which app a command looks at, and how its snapshot is obtained.
public struct Target: Sendable {
    public var device: String?
    public var app: String?
    /// Read a saved snapshot instead of asking a running app.
    public var snapshotFile: String?
    /// Seconds to wait for the app's agent to appear (right after launching it).
    public var wait: Double
    /// `ios-simulator` or `macos`; nil: wherever the one answering app is.
    public var platform: String?
    /// macOS: the window to look at, by number or title; nil: the key window.
    public var window: String?
    /// Seconds to wait at most for the screen to settle (no request running, two snapshots
    /// in a row alike) before the snapshot is taken; 0: take it at once.
    public var settle: Double = 0

    public init(device: String?, app: String?, snapshotFile: String?, wait: Double = 0, platform: String? = nil, window: String? = nil) {
        self.device = device
        self.app = app
        self.snapshotFile = snapshotFile
        self.wait = wait
        self.platform = platform
        self.window = window
    }
}

/// A running app's agent and the platform that talks to it.
public struct Connection: Sendable {
    public var platform: any Platform
    public var agent: RunningAgent

    public func snapshot(window: String?) throws -> Snapshot {
        do {
            return try platform.snapshot(of: agent, window: window)
        } catch var error as APVTError {
            error.message = "\(agent.title): \(error.message.replacingOccurrences(of: "the agent refused snapshot: ", with: ""))"
            throw error
        }
    }
}

public enum Session {
    public static let platforms: [any Platform] = [IOSSimulatorPlatform(), MacOSPlatform()]

    public static func platform(_ id: String) throws -> any Platform {
        guard let platform = platforms.first(where: { $0.id == id }) else {
            throw APVTError(.usage, "unknown platform \"\(id)\"", fix: ["--platform " + platforms.map(\.id).joined(separator: " | ")])
        }
        return platform
    }

    /// The platforms a target can be on: the named one; the simulator's when a device is named;
    /// else all of them.
    static func candidates(_ target: Target) throws -> [any Platform] {
        if let id = target.platform { return [try platform(id)] }
        if target.device != nil { return [try platform(Snapshot.iOSSimulator)] }
        return platforms
    }

    /// The one app the command is about: named by --app, or the only one whose agent answers,
    /// on whichever platform it runs. With --wait, waits for it to appear and to have run for
    /// a moment (its first screen built).
    public static func connect(_ target: Target) throws -> Connection {
        let searched = try candidates(target)
        let deadline = Date().addingTimeInterval(target.wait)
        while true {
            var found: [Connection] = []
            for platform in searched {
                let agents: [RunningAgent]
                // Searching everywhere, a platform that cannot even look (no simulator runtime
                // installed) has no agents; asked for by name, its error is the answer.
                if searched.count == 1 { agents = try platform.agents(device: target.device) } else { agents = (try? platform.agents(device: target.device)) ?? [] }
                found += agents.map { Connection(platform: platform, agent: $0) }
            }
            let candidates = target.app.map { app in
                found.filter { $0.agent.bundleId == app || $0.agent.name == app || String($0.agent.pid) == app }
            } ?? found
            // Ping together: each suspended app costs the whole timeout.
            nonisolated(unsafe) var answers = [Bool](repeating: false, count: candidates.count)
            DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
                let ok = candidates[i].platform.ping(candidates[i].agent, timeout: 2)
                answers[i] = ok
            }
            let answering = candidates.indices.filter { answers[$0] }.map { candidates[$0] }
            switch answering.count {
            case 1:
                // A just-launched app is still building its first screen.
                if target.wait > 0 {
                    let remaining = 1.5 - Date().timeIntervalSince(answering[0].agent.startedAt)
                    if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
                }
                return answering[0]
            case 0:
                // Keep waiting for the app that is being launched; other apps may be suspended.
                if Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.5)
                    continue
                }
                if candidates.isEmpty { throw try notRunning(searched, target) }
                let names = candidates.map(\.agent.title).joined(separator: ", ")
                var why: [String] = []
                var fix: [String] = []
                for platform in searched {
                    let silent = candidates.filter { $0.platform.id == platform.id }.map(\.agent)
                    guard !silent.isEmpty else { continue }
                    let explanation = platform.explainSilence(of: silent)
                    if let reason = explanation.why { why.append(reason) }
                    fix += explanation.fix.filter { !fix.contains($0) }
                }
                throw APVTError(.agent, "\(names) did not answer within 2s", why: why.joined(separator: " "), fix: fix)
            default:
                throw APVTError(.usage, "\(answering.count) apps with the agent are answering; say which one",
                                fix: answering.map { c in
                                    let a = c.agent
                                    let sameId = answering.filter { $0.agent.bundleId == a.bundleId }
                                    var option = "--app \(a.bundleId)"
                                    if sameId.count > 1 {
                                        // The same app on two platforms, or two instances of it.
                                        option = sameId.filter { $0.platform.id == c.platform.id }.count > 1 ? "--app \(a.pid)" : "--app \(a.bundleId) --platform \(c.platform.id)"
                                    }
                                    return "\(option)   # \(a.name), pid \(a.pid), \(a.place)"
                                })
            }
        }
    }

    private static func notRunning(_ searched: [any Platform], _ target: Target) throws -> APVTError {
        let what = target.app.map { "\($0) is not running with the agent" } ?? "no app with the apvt agent is running"
        if let crash = Flight.recentCrash(app: target.app) {
            return APVTError(.environment, what, why: CrashFormatter.short(crash),
                             fix: ["apvt crash   # the cause, the line, what came just before", "apvt launch \(crash.app)   # after the fix"])
        }
        if searched.count == 1 {
            let explanation = try searched[0].explainNoAgent(app: target.app, device: target.device)
            return APVTError(.environment, what, why: explanation.why, fix: explanation.fix + ["apvt status   # shows setup, running apps and their agents"])
        }
        // Looked everywhere: every platform says how an app gets the agent there.
        var why: [String] = []
        var fix: [String] = []
        for platform in searched {
            do {
                let explanation = try platform.explainNoAgent(app: target.app, device: target.device)
                if let reason = explanation.why { why.append(reason) }
                fix += explanation.fix
            } catch let error as APVTError {
                // "no simulator is booted": a fact about that platform, not the failure.
                why.append("\(platform.id): \(error.message).")
                fix += error.fix.map { "\($0)   # \(platform.id)" }.prefix(1)
            }
        }
        return APVTError(.environment, what, why: why.joined(separator: " "), fix: fix + ["apvt status   # shows setup, running apps and their agents"])
    }

    /// A fresh snapshot from the app, or a saved one.
    public static func snapshot(_ target: Target) throws -> (IndexedSnapshot, Connection?) {
        if let file = target.snapshotFile {
            let data: Data
            do { data = try Data(contentsOf: URL(fileURLWithPath: file)) } catch {
                throw APVTError(.io, "could not read \(file)", why: error.localizedDescription)
            }
            do {
                return (IndexedSnapshot(try JSONDecoder().decode(Snapshot.self, from: data)), nil)
            } catch {
                throw APVTError(.io, "\(file) is not an apvt snapshot", why: "\(error)", fix: ["apvt inspect --save \(file)   # writes one"])
            }
        }
        let connection = try connect(target)
        if target.settle > 0 {
            return (try settled(connection, window: target.window, timeout: target.settle).snapshot, connection)
        }
        return (IndexedSnapshot(try connection.snapshot(window: target.window)), connection)
    }

    public struct Settled {
        public var snapshot: IndexedSnapshot
        public var seconds: Double
        /// false: the timeout came first (still loading or animating).
        public var settled: Bool
    }

    /// Snapshots until two in a row lay out alike and no request is running (an animation,
    /// a spinner or a load finished), or until the timeout.
    public static func settled(_ connection: Connection, window: String?, timeout: Double) throws -> Settled {
        let start = Date()
        // The first look at an app can take 5 s by itself (SwiftUI's types are looked up then):
        // the time the screen has to settle starts after it.
        var looked: Date?
        var previous: [String]?
        while true {
            let snapshot = IndexedSnapshot(try connection.snapshot(window: window))
            let waited = looked.map { Date().timeIntervalSince($0) } ?? 0
            looked = looked ?? Date()
            // System chrome (remote views, the titlebar) comes and goes on its own.
            let entries = snapshot.entries.filter { !$0.system }
            let layout = entries.map { e in
                // (As Double: a private view's frame can be larger than an Int holds.)
                // + 0 makes a rounded -0.0 read 0.0.
                let f = e.frame
                return "\(e.node.type)|\(e.node.text?.string ?? "")|\(f.x.rounded() + 0),\(f.y.rounded() + 0),\(f.width.rounded()),\(f.height.rounded())"
            }
            let quiet = (snapshot.snapshot.runtime?.pending ?? 0) == 0
            let elapsed = Date().timeIntervalSince(start)
            if quiet, layout == previous { return Settled(snapshot: snapshot, seconds: elapsed, settled: true) }
            if waited >= timeout, previous != nil {
                var s = snapshot
                var why = quiet ? "something moving" : "\(snapshot.snapshot.runtime?.pending ?? 0) request(s) still running"
                if quiet, let previous {
                    let moving = previous.count == layout.count
                        ? zip(entries, zip(previous, layout)).filter { $0.1.0 != $0.1.1 }.map { "@\($0.0.ref) \($0.0.node.type)" }
                        : ["the number of views changes (\(previous.count) → \(layout.count))"]
                    if !moving.isEmpty { why += ": " + moving.prefix(4).joined(separator: ", ") + (moving.count > 4 ? ", …" : "") }
                }
                s.snapshot.notes.append("the screen had not settled after \(Int(timeout))s (\(why)): this is how it looked then")
                return Settled(snapshot: IndexedSnapshot(s.snapshot), seconds: elapsed, settled: false)
            }
            previous = layout
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// The app stopped answering after a tap or typing: what the flight file says, when it crashed.
    static func stoppedAnswering(_ agent: RunningAgent, after: String, why: String) -> APVTError {
        Thread.sleep(forTimeInterval: 0.3)
        if let crash = Flight.recentCrash(app: "\(agent.pid)", within: 60) {
            return APVTError(.agent, "\(agent.title) crashed after \(after)", why: crash.cause,
                             fix: ["apvt crash   # where, and what came just before"])
        }
        return APVTError(.agent, "\(agent.title) stopped answering after \(after)", why: why,
                         fix: ["apvt crash   # if it crashed", "apvt logs --level hang   # if it is frozen (it answers again once the main thread is free)"])
    }

    public static func save(_ snapshot: Snapshot, to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            try encoder.encode(snapshot).write(to: URL(fileURLWithPath: path))
        } catch {
            throw APVTError(.io, "could not write \(path)", why: error.localizedDescription)
        }
    }
}

extension Session {
    /// Types into whatever has keyboard focus in the app (`apvt type`).
    public static func type(_ target: Target, text: String, replace: Bool, submit: Bool) throws -> (AgentTypeResponse, RunningAgent) {
        let connection = try connect(target)
        let (platform, agent) = (connection.platform, connection.agent)
        let data: Data
        do {
            data = try platform.rawRequest(AgentRequest(cmd: "type", text: text, replace: replace, submit: submit, window: target.window), to: agent)
        } catch var error as APVTError {
            // The agent answers ok:false when nothing has focus; say what to do about it.
            error.message = "\(agent.title): \(error.message.replacingOccurrences(of: "the agent refused type: ", with: ""))"
            if error.fix.isEmpty {
                error.fix = [platform.focusAdvice, platform.rebuildAdvice + "   # if the agent says unknown cmd type"]
            }
            throw error
        }
        guard let response = try? JSONDecoder().decode(AgentTypeResponse.self, from: data) else {
            // Typing (above all --submit) can run app code that crashes before the agent answers.
            if !platform.ping(agent, timeout: 2) {
                throw Session.stoppedAnswering(agent, after: "typing",
                                               why: "the app most likely crashed or froze in code that the text or Return triggered (an .onSubmit, a delegate, a binding).")
            }
            let message = (try? JSONDecoder().decode(AgentErrorResponse.self, from: data))?.error ?? String(decoding: data, as: UTF8.self)
            throw APVTError(.agent, "\(agent.title): the agent did not type", why: message, fix: [platform.rebuildAdvice])
        }
        guard response.ok else {
            throw APVTError(.agent, "\(agent.title): \(response.error ?? "typing failed")",
                            why: response.focused.map { "focused: \($0)" }, fix: [platform.focusAdvice])
        }
        return (response, agent)
    }

    /// The platform an app reference belongs to: a `.app` says it in its Info.plist; anything
    /// else is the bundle id of an app installed on a simulator.
    static func platform(forApp app: String, named: String?) throws -> any Platform {
        if let named { return try platform(named) }
        guard AppBundle.looksLikePath(app) else { return try platform(Snapshot.iOSSimulator) }
        let bundle = try AppBundle(path: app)
        switch bundle.platform {
        case .macOS: return try platform(Snapshot.macOS)
        case .iOSSimulator: return try platform(Snapshot.iOSSimulator)
        case .iOSDevice:
            throw APVTError(.usage, "\(bundle.url.lastPathComponent) cannot be launched by apvt", why: bundle.platformDescription,
                            fix: ["build it for the simulator: xcodebuild … -destination 'platform=iOS Simulator,name=<device>' build"])
        case .macCatalyst, .other:
            throw APVTError(.usage, "\(bundle.url.lastPathComponent) cannot be launched by apvt", why: bundle.platformDescription)
        }
    }

    /// Starts (or restarts) an app with the agent and waits for it to answer (`apvt launch`).
    public static func launch(_ options: LaunchOptions, platform named: String? = nil) throws -> LaunchReport {
        try platform(forApp: options.app, named: named).launch(options)
    }

    /// Environment that makes an app launched by someone else (Xcode's Run, Xcode MCP, a scheme)
    /// load the agent. `app`: a macOS `.app`; nil: the iOS Simulator.
    public static func launchEnvironment(app: String?, device: String?, identity: String? = nil) throws -> [String: String] {
        guard let app else {
            return try platform(Snapshot.iOSSimulator).launchEnvironment(LaunchOptions(app: "", device: device))
        }
        let platform = try platform(forApp: app, named: nil)
        return try platform.launchEnvironment(LaunchOptions(app: app, device: device, identity: identity))
    }

    public static func launchEnvironment(device: String?) throws -> [String: String] {
        try launchEnvironment(app: nil, device: device)
    }

    /// Booted simulators and their agents, and the macOS apps that have one.
    public static func status(device: String?) throws -> PlatformStatus {
        var status = try platform(Snapshot.iOSSimulator).status(device: device)
        if device == nil {
            status.agents = try platform(Snapshot.macOS).agents(device: nil)
        }
        return status
    }
}
