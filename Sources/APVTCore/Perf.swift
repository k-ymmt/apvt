import APVTModel
import Foundation

extension Session {
    /// Opens, closes or asks about the agent's perf window (`apvt perf`).
    public static func perf(_ target: Target, _ command: PerfCommand) throws -> (PerfResponse, RunningAgent) {
        let data: Data
        let agent: RunningAgent
        do {
            (data, agent) = try payloadRequest(target, cmd: "perf", payload: command)
        } catch let error as APVTError where error.message.contains("the agent refused perf: ") {
            let reason = error.message.components(separatedBy: "the agent refused perf: ").last ?? error.message
            let app = target.app.map { "\($0): " } ?? ""
            if reason.contains("no perf window") {
                throw APVTError(.usage, app + reason, fix: ["apvt perf start   # then use the app, then apvt perf stop",
                                                            "apvt perf --for 3   # or measure the next 3 seconds"])
            }
            throw APVTError(.environment, app + "cannot measure: " + reason,
                            why: "apvt perf reads SwiftUI's AttributeGraph profiler, a private API looked up by name; this OS may not have it, or the app may not use SwiftUI.",
                            fix: ["apvt logs --level hang   # main-thread hangs are recorded without it"])
        }
        guard let response = try? AgentWire.runtimeDecoder().decode(PerfResponse.self, from: data) else {
            throw APVTError(.agent, "\(agent.title): the agent did not answer perf", why: String(decoding: data.prefix(300), as: UTF8.self))
        }
        return (response, agent)
    }
}

/// What `apvt perf` makes of a window: frames, the view types whose bodies ran most, and
/// findings. Judged here, not in the agent.
public struct PerfReport: Codable, Sendable {
    public struct Frames: Codable, Sendable, Equatable {
        public var count: Int
        /// The usual interval (the display's refresh: 16.7 ms at 60 Hz, 8.3 at 120).
        public var medianMs: Double
        /// Intervals over `PerfAnalysis.slowFrameMs`: a frame (or more) was missed.
        public var slow: Int
        public var worstMs: Double
        public var worstAt: Double
        /// When the slow frames came, in seconds from the start (the 8 worst, in time order).
        public var slowAt: [Double]
        /// Slow frames left out because apvt's own agent held the main thread then (a
        /// snapshot for --settle or inspect).
        public var slowByApvt: Int
    }

    /// One view type: its instances' bodies added up.
    public struct View: Codable, Sendable, Equatable {
        /// `RowView` (generic arguments left out).
        public var type: String
        public var modifier: Bool
        /// `app` (defined in the app bundle), `swiftui`, or nil (another framework's, or not told).
        public var module: String?
        /// Instances AttributeGraph knows, and those evaluated in the window.
        public var instances: Int
        public var evaluated: Int
        public var updates: Int
        public var changes: Int
        public var ms: Double
        /// The ForEach rows evaluated, when the rows are numbered: `index 0–19`.
        public var rows: String?

        public var msPerUpdate: Double { updates == 0 ? 0 : ms / Double(updates) }
        /// Share of evaluations whose result was the same as before.
        public var unchanged: Double { updates == 0 ? 0 : Double(max(updates - changes, 0)) / Double(updates) }
    }

    public struct Finding: Codable, Sendable, Equatable {
        /// `slow-body`, `over-invalidation`, `slow-frames`.
        public var kind: String
        public var type: String?
        public var message: String
        public var fix: String?
    }

    public var app: String
    public var platform: String
    public var seconds: Double
    public var frames: Frames?
    /// The types shown: the app's (with --all, then the others), most updates first.
    public var views: [View]
    /// The types not defined in the app (SwiftUI's), left out unless --all.
    public var hidden: [View]
    public var totals: PerfGraphTotals?
    public var findings: [Finding]
    public var archiveMs: Int?
}

public enum PerfAnalysis {
    /// A frame interval over this missed at least one frame at 60 Hz.
    public static let slowFrameMs = 33.4
    /// A body slower than this per evaluation cannot fit in a 60 Hz frame.
    public static let slowBodyMs = 16.0
    /// Over-invalidation: at least this many instances, this many evaluations, and this share
    /// of results unchanged. (macOS counts changes exactly; the simulator only roughly.)
    public static let manyInstances = 3
    public static let manyUpdates = 10
    public static let mostlyUnchanged = 0.8

    public static func report(_ response: PerfResponse, app: String, platform: String, all: Bool = false) -> PerfReport {
        let frames = response.frames.flatMap { summarize($0, agentWork: response.agentWork ?? []) }
        var byType: [String: PerfReport.View] = [:]
        var rowNumbers: [String: [Int]] = [:]
        var rowLabel: [String: String] = [:]
        for body in response.bodies ?? [] {
            let name = displayName(body.type)
            let key = (body.modifier ? "modifier:" : "") + name
            var view = byType[key] ?? PerfReport.View(type: name, modifier: body.modifier, module: body.module, instances: 0, evaluated: 0,
                                                       updates: 0, changes: 0, ms: 0)
            view.instances += 1
            if body.updates > 0 {
                view.evaluated += 1
                if let hint = body.hint, let space = hint.lastIndex(of: " "), let n = Int(hint[hint.index(after: space)...]) {
                    rowNumbers[key, default: []].append(n)
                    rowLabel[key] = String(hint[..<space])
                }
            }
            view.updates += body.updates
            view.changes += body.changes
            view.ms += body.ms
            if view.module == nil { view.module = body.module }
            byType[key] = view
        }
        for (key, numbers) in rowNumbers {
            let sorted = numbers.sorted()
            byType[key]?.rows = "\(rowLabel[key] ?? "index") " + (sorted.count == 1 ? "\(sorted[0])" : "\(sorted.first!)–\(sorted.last!)")
        }
        let evaluated = byType.values.filter { $0.updates > 0 }.sorted {
            ($0.updates, $0.ms, $1.type) > ($1.updates, $1.ms, $0.type)
        }
        // SwiftUI's own types are not the app's to fix. An agent that could not tell the
        // app's types (none found) leaves them all in.
        let ownsAny = (response.bodies ?? []).contains { $0.module == "app" }
        let mine = evaluated.filter { !ownsAny || $0.module == "app" }
        let others = evaluated.filter { ownsAny && $0.module != "app" }
        return PerfReport(app: app, platform: platform, seconds: response.seconds ?? 0, frames: frames,
                          views: all ? mine + others : mine, hidden: all ? [] : others,
                          totals: response.totals, findings: findings(mine, frames: frames), archiveMs: response.archiveMs)
    }

    /// `CardView<Text, EmptyView>` → `CardView`; `Foo.Bar` → `Foo.Bar`.
    public static func displayName(_ type: String) -> String {
        String(type.prefix { $0 != "<" })
    }

    static func summarize(_ list: [PerfFrame], agentWork: [PerfFrame]) -> PerfReport.Frames? {
        guard !list.isEmpty else { return nil }
        let sorted = list.map(\.ms).sorted()
        // A frame whose interval overlaps the agent's own work was (at least partly) delayed by apvt.
        func byApvt(_ f: PerfFrame) -> Bool {
            agentWork.contains { w in w.t - w.ms / 1000 < f.t && f.t - f.ms / 1000 < w.t }
        }
        let late = list.filter { $0.ms > slowFrameMs }
        let slow = late.filter { !byApvt($0) }
        let worst = slow.max { $0.ms < $1.ms }
        return PerfReport.Frames(count: list.count, medianMs: sorted[sorted.count / 2], slow: slow.count, worstMs: worst?.ms ?? 0, worstAt: worst?.t ?? 0,
                                 slowAt: slow.sorted { $0.ms > $1.ms }.prefix(8).map(\.t).sorted(), slowByApvt: late.count - slow.count)
    }

    static func findings(_ views: [PerfReport.View], frames: PerfReport.Frames?) -> [PerfReport.Finding] {
        var out: [PerfReport.Finding] = []
        let slowBodies = views.filter { $0.msPerUpdate > slowBodyMs }.sorted { $0.msPerUpdate > $1.msPerUpdate }
        for view in slowBodies {
            out.append(.init(kind: "slow-body", type: view.type,
                             message: "\(view.type): body takes \(ms(view.msPerUpdate)) per evaluation (\(view.updates)×, \(ms(view.ms)) in all), more than a frame at 60 Hz",
                             fix: "move the work out of body (sorting, formatting, decoding, images): do it once in the model or a .task and keep the result in state; body should only build views"))
        }
        for view in views where view.evaluated >= manyInstances && view.updates >= manyUpdates && view.unchanged >= mostlyUnchanged {
            let what = view.evaluated == view.instances ? "all \(view.instances) instances" : "\(view.evaluated) of \(view.instances) instances"
            out.append(.init(kind: "over-invalidation", type: view.type,
                             message: "\(view.type): \(what) evaluated \(view.updates)× with the same result \(Int((view.unchanged * 100).rounded()))% of the time: likely invalidated by state they do not show",
                             fix: "pass \(view.type) the values it shows instead of a whole ObservableObject, or make the model @Observable so a view updates only for the properties it reads; or split the state"))
        }
        if let frames, frames.slow > 0 {
            let at = frames.slowAt.map { "+\(String(format: "%.2f", $0))s" }.joined(separator: " ")
            var message = "\(frames.slow) slow frame\(frames.slow == 1 ? "" : "s") (over \(ms(slowFrameMs)), worst \(ms(frames.worstMs))) at \(at)"
            if let heavy = slowBodies.first {
                message += "; \(heavy.type)'s body (\(ms(heavy.msPerUpdate)) × \(heavy.updates)) is the likely cause"
                out.append(.init(kind: "slow-frames", type: heavy.type, message: message, fix: nil))
            } else {
                message += "; no SwiftUI body explains them: layout, drawing, images or other main-thread work"
                out.append(.init(kind: "slow-frames", type: nil, message: message,
                                 fix: "apvt logs --level hang (a second or more) · Instruments' Time Profiler for shorter stalls"))
            }
        }
        return out
    }

    static func ms(_ value: Double) -> String {
        value >= 10 ? "\(Int(value.rounded())) ms" : String(format: "%.1f ms", value)
    }
}

/// What `apvt perf` prints.
public enum PerfFormatter {
    public static func text(_ report: PerfReport, top: Int) -> String {
        var lines = ["perf: \(report.app), \(String(format: "%.1f", report.seconds))s"]
        if let f = report.frames {
            let hz = f.medianMs > 0 ? Int((1000 / f.medianMs).rounded()) : 0
            var line = "frames: \(f.count), every \(String(format: "%.1f", f.medianMs)) ms (\(hz) Hz), \(f.slow) slow (over \(PerfAnalysis.ms(PerfAnalysis.slowFrameMs)))"
            if f.slow > 0 { line += ", worst \(PerfAnalysis.ms(f.worstMs)) at +\(String(format: "%.2f", f.worstAt))s" }
            if f.slowByApvt > 0 { line += "; \(f.slowByApvt) more while apvt itself was reading the screen (left out)" }
            lines.append(line)
        } else {
            lines.append("frames: not recorded (no window on screen)")
        }
        let evaluations = report.views.reduce(0) { $0 + $1.updates } + report.hidden.reduce(0) { $0 + $1.updates }
        let bodyMs = report.views.reduce(0) { $0 + $1.ms } + report.hidden.reduce(0) { $0 + $1.ms }
        var bodies = "bodies: \(evaluations) evaluation\(evaluations == 1 ? "" : "s"), \(PerfAnalysis.ms(bodyMs))"
        if let t = report.totals { bodies += " (all SwiftUI updates: \(t.updates), \(PerfAnalysis.ms(t.ms)))" }
        lines.append(bodies)
        if report.views.isEmpty {
            lines.append(report.hidden.isEmpty ? "  no SwiftUI body was evaluated in the window: nothing changed on screen, or the screen is not SwiftUI"
                                               : "  only SwiftUI's own views were evaluated (--all lists them)")
        } else {
            lines.append("  updates  inst  ms/upd  total ms  same  view")
            for view in report.views.prefix(top) {
                let inst = view.evaluated == view.instances ? "\(view.instances)" : "\(view.evaluated)/\(view.instances)"
                var name = view.type
                if view.modifier { name += " (modifier)" }
                if view.module != "app" { name += " (SwiftUI)" }
                if let rows = view.rows { name += " [\(rows)]" }
                lines.append("  " + pad("\(view.updates)", 7) + " " + pad(inst, 5) + " " + pad(fixed(view.msPerUpdate), 7) + " "
                             + pad(fixed(view.ms), 9) + " " + pad("\(Int((view.unchanged * 100).rounded()))%", 5) + "  " + name)
            }
        }
        var more: [String] = []
        if report.views.count > top { more.append("\(report.views.count - top) more type\(report.views.count - top == 1 ? "" : "s") (--top \(report.views.count))") }
        if !report.hidden.isEmpty {
            let n = report.hidden.reduce(0) { $0 + $1.updates }
            more.append("\(report.hidden.count) SwiftUI type\(report.hidden.count == 1 ? "" : "s"), \(n) update\(n == 1 ? "" : "s") (--all)")
        }
        if !more.isEmpty { lines.append("  … " + more.joined(separator: "; ")) }
        if report.findings.isEmpty {
            lines.append("no findings")
        } else {
            lines.append("findings:")
            for finding in report.findings {
                lines.append("  \(finding.kind) \(finding.message)")
                if let fix = finding.fix { lines.append("    fix: \(fix)") }
            }
        }
        return lines.joined(separator: "\n")
    }

    static func pad(_ s: String, _ width: Int) -> String {
        String(repeating: " ", count: max(width - s.count, 0)) + s
    }

    static func fixed(_ value: Double) -> String {
        value >= 100 ? String(format: "%.0f", value) : value >= 1 ? String(format: "%.1f", value) : String(format: "%.2f", value)
    }
}
