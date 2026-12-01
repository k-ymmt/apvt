import APVTModel
import Darwin
import Foundation

/// `apvt crash`: why the app died. Two sources: the agent's flight file
/// (`/tmp/apvt-<uid>/flight-<pid>.log`, see Agent/Shared/CrashMonitor.swift): what the app
/// printed and requested just before, the hangs, the signal or exception and its frames; and
/// the system's crash report (`~/Library/Logs/DiagnosticReports/*.ips`, written a few seconds
/// later, simulator apps included): the exception type, the runtime's message, the crashed
/// thread symbolicated with file:line where the build has debug info.
public struct Flight: Sendable {
    public struct Event: Sendable, Codable, Equatable {
        public var kind: String
        /// Seconds since the process started.
        public var t: Double?
        public var text: String
    }

    public var path: String
    public var app: String
    /// The executable's name: the image the app's own frames are in.
    public var executable: String?
    public var pid: Int32
    public var start: Date
    /// When the file was last written: the crash time, for a crash.
    public var modified: Date
    public var events: [Event] = []
    public var signal: (number: Int32, name: String)?
    public var exception: String?
    public var exceptionStack: [String] = []
    /// What the process had written to stderr and the agent had not read yet.
    public var stderrTail: [String] = []
    /// The crashed thread's frames, as `backtrace_symbols` writes them.
    public var frames: [String] = []
    public var exited = false

    public var crashed: Bool { signal != nil || exception != nil }
    /// `MyApp (dev.example.app, pid 12)`, as apvt names running apps.
    public var title: String { executable.map { "\($0) (\(app), pid \(pid))" } ?? "\(app) (pid \(pid))" }
    public var running: Bool { kill(pid, 0) == 0 || errno == EPERM }

    public static func parse(_ text: String, path: String, modified: Date) -> Flight? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "apvt-flight 1" else { return nil }
        lines.removeFirst()
        var flight = Flight(path: path, app: "?", pid: 0, start: modified, modified: modified)
        var section = ""
        for line in lines {
            if section == "frames" {
                if !line.isEmpty { flight.frames.append(line) }
                continue
            }
            if section == "errtail" {
                if line == "frames" { section = "frames"; continue }
                if !line.isEmpty { flight.stderrTail.append(line) }
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard let kind = parts.first, !kind.isEmpty else { continue }
            switch kind {
            case "app": flight.app = parts.dropFirst().joined(separator: " ")
            case "exe": flight.executable = parts.dropFirst().joined(separator: " ")
            case "pid": flight.pid = Int32(parts.count > 1 ? parts[1] : "") ?? 0
            case "start": flight.start = Date(timeIntervalSince1970: Double(parts.count > 1 ? parts[1] : "") ?? 0)
            case "frames": section = "frames"
            case "errtail": section = "errtail"
            case "signal":
                // "signal - 5 SIGTRAP"
                let rest = (parts.count > 2 ? parts[2] : "").split(separator: " ")
                flight.signal = (Int32(rest.first ?? "") ?? 0, rest.count > 1 ? String(rest[1]) : "?")
            default:
                let t = parts.count > 1 ? Double(parts[1]) : nil
                let text = parts.count > 2 ? parts[2] : ""
                switch kind {
                case "exception": flight.exception = text
                case "stack": flight.exceptionStack = text.components(separatedBy: " | ")
                case "exit": flight.exited = true
                default: flight.events.append(Event(kind: kind, t: t, text: text))
                }
            }
        }
        return flight
    }

    public static func read(_ path: String) -> Flight? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? Date()
        return parse(String(decoding: data, as: UTF8.self), path: path, modified: modified)
    }

    /// The flight files there are, newest first.
    public static func all() -> [Flight] {
        let dir = AgentWire.directory(uid: getuid())
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasPrefix("flight-") && $0.hasSuffix(".log") }
            .compactMap { read(dir + "/" + $0) }
            .sorted { $0.modified > $1.modified }
    }

    /// The last run of an app (bundle id, name or pid) that crashed, if it is the app's last run.
    public static func recentCrash(app: String?, within seconds: Double = 600) -> Flight? {
        let runs = all().filter { app == nil || $0.matches(app!) }
        guard let last = runs.first, last.crashed, !last.running, Date().timeIntervalSince(last.modified) < seconds else { return nil }
        return last
    }

    public func matches(_ app: String) -> Bool {
        self.app == app || "\(pid)" == app || self.app.split(separator: ".").last.map(String.init)?.lowercased() == app.lowercased()
    }

    /// One line: what killed it.
    public var cause: String {
        if let exception { return "uncaught exception \(exception)" }
        if let message = runtimeMessage { return message + (signal.map { " (\($0.name))" } ?? "") }
        if let signal { return "\(signal.name) (\(Flight.meaning(signal.name)))" }
        return "no crash recorded"
    }

    /// Swift's `Fatal error: …` and the like, from what the app wrote to stderr just before.
    public var runtimeMessage: String? {
        let lines = stderrTail + events.filter { $0.kind == "err" }.suffix(5).map(\.text)
        return lines.last { $0.contains("Fatal error") || $0.contains("fatal error") || $0.contains("Precondition failed") || $0.contains("Assertion failed") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func meaning(_ signal: String) -> String {
        switch signal {
        case "SIGTRAP": return "a Swift runtime error or a trap: force unwrap of nil, index out of range, fatalError, overflow"
        case "SIGABRT": return "abort: an uncaught exception or a failed assertion in a framework"
        case "SIGSEGV", "SIGBUS": return "bad memory access: a dangling or nil pointer, unsafe code, a stack overflow"
        case "SIGILL": return "an illegal instruction"
        case "SIGFPE": return "an arithmetic error"
        default: return "a signal"
        }
    }
}

/// The system's crash report for a process.
public struct CrashReport: Sendable, Codable {
    public struct Frame: Sendable, Codable {
        public var image: String
        public var symbol: String?
        public var offset: Int?
        public var file: String?
        public var line: Int?
        public var app: Bool
    }

    public var path: String
    public var exceptionType: String?
    public var signal: String?
    public var messages: [String]
    public var thread: Int?
    public var queue: String?
    public var frames: [Frame]

    /// A report is a JSON header line, then the report's JSON.
    public static func parse(_ text: String, path: String, appImage: String?) -> (pid: Int32?, report: CrashReport)? {
        guard let newline = text.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: newline)...].utf8)) as? [String: Any] else { return nil }
        let pid = (body["pid"] as? Int).map(Int32.init)
        let exception = body["exception"] as? [String: Any]
        var messages: [String] = []
        if let asi = body["asi"] as? [String: Any] {
            for value in asi.values { messages += (value as? [String]) ?? [] }
        }
        if let reason = (body["crashInfo"] as? [String: Any])?["reason"] as? String { messages.append(reason) }
        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let procName = body["procName"] as? String ?? appImage
        let procPath = body["procPath"] as? String
        let bundleDir = procPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let faulting = body["faultingThread"] as? Int ?? threads.firstIndex { ($0["triggered"] as? Bool) == true }
        var frames: [Frame] = []
        var queue: String?
        if let faulting, faulting < threads.count {
            queue = threads[faulting]["queue"] as? String
            for f in (threads[faulting]["frames"] as? [[String: Any]]) ?? [] {
                let index = f["imageIndex"] as? Int ?? -1
                let image = index >= 0 && index < images.count ? images[index] : [:]
                let name = image["name"] as? String ?? "?"
                let imagePath = image["path"] as? String ?? ""
                let isApp = name == procName || (bundleDir.map { !$0.isEmpty && imagePath.hasPrefix($0) } ?? false)
                frames.append(Frame(image: name, symbol: f["symbol"] as? String, offset: f["symbolLocation"] as? Int,
                                    file: f["sourceFile"] as? String, line: f["sourceLine"] as? Int, app: isApp))
            }
        }
        let report = CrashReport(path: path, exceptionType: exception?["type"] as? String, signal: exception?["signal"] as? String,
                                 messages: messages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                                 thread: faulting, queue: queue, frames: frames)
        return (pid, report)
    }

    static var directory: String { NSHomeDirectory() + "/Library/Logs/DiagnosticReports" }

    /// The report of `pid`, written after `since`.
    public static func find(pid: Int32, since: Date, appImage: String?) -> CrashReport? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory)) ?? []
        let candidates = names.filter { $0.hasSuffix(".ips") }.compactMap { name -> (String, Date)? in
            let path = directory + "/" + name
            guard let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, date >= since.addingTimeInterval(-5) else { return nil }
            return (path, date)
        }.sorted { $0.1 > $1.1 }
        for (path, _) in candidates.prefix(30) {
            guard let data = fm.contents(atPath: path) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            guard text.contains("\"pid\" : \(pid)") || text.contains("\"pid\":\(pid)") else { continue }
            if let (found, report) = parse(text, path: path, appImage: appImage), found == pid { return report }
        }
        return nil
    }
}

public enum CrashFormatter {
    /// `apvt crash`: the cause first, then where, then what happened just before.
    public static func text(_ flight: Flight, report: CrashReport?, lines: Int = 8) -> String {
        var out: [String] = []
        let ago = Int(Date().timeIntervalSince(flight.modified))
        let after = flight.modified.timeIntervalSince(flight.start)
        out.append("\(flight.title) crashed \(CrashFormatter.duration(Double(ago))) ago, \(String(format: "%.1f", after))s after it started")
        var cause = flight.cause
        if flight.exception == nil, flight.runtimeMessage == nil, let message = report?.messages.first {
            cause = message + (flight.signal.map { " (\($0.name))" } ?? "")
        }
        if let type = report?.exceptionType { cause += " · \(type)" }
        out.append("cause: \(cause)")
        let appFrames = report?.frames.filter(\.app) ?? []
        if let top = appFrames.first {
            out.append("where: \(describe(top))")
        } else if let top = flight.frames.lazy.compactMap({ appFrame($0, app: flight) }).first {
            out.append("where: \(top)")
        }
        if let report, !report.frames.isEmpty {
            let thread = report.thread.map { $0 == 0 ? "the main thread" : "thread \($0)" } ?? "the crashed thread"
            out.append("\(thread)\(report.queue.map { " (\($0))" } ?? ""), the app's frames marked ▸:")
            // An exception's abort and throw frames come first: start near the app's frames.
            let firstApp = report.frames.firstIndex(where: \.app) ?? 0
            let start = firstApp > 10 ? firstApp - 4 : 0
            if start > 0 { out.append("    … \(start) frames above (abort, the exception's throw)") }
            let end = min(report.frames.count, start + 16)
            for i in start..<end {
                let frame = report.frames[i]
                out.append("  \(frame.app ? "▸" : " ") \(i) \(describe(frame))")
            }
            if report.frames.count > end { out.append("    … \(report.frames.count - end) more") }
        } else if !flight.exceptionStack.isEmpty || !flight.frames.isEmpty {
            out.append("the crashed thread (the system's report is not written yet: apvt crash again in a few seconds):")
            for line in (flight.exceptionStack.isEmpty ? flight.frames : flight.exceptionStack).prefix(16) {
                out.append("    " + line.trimmingCharacters(in: .whitespaces))
            }
        }
        let before = flight.events.filter { ["out", "err", "net", "hang"].contains($0.kind) }.suffix(lines)
        if !before.isEmpty {
            out.append("just before (seconds since start):")
            for e in before { out.append("  " + event(e)) }
        }
        if let report { out.append("report: \(report.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))") }
        out.append("next: fix it, then apvt run (or apvt launch) and repeat what crashed it (apvt tap …)")
        return out.joined(separator: "\n")
    }

    static func event(_ e: Flight.Event) -> String {
        let t = e.t.map { String(format: "+%.3fs", $0) } ?? "      "
        switch e.kind {
        case "net":
            // "4 GET 503 120 https://…"
            let p = e.text.split(separator: " ", maxSplits: 4).map(String.init)
            guard p.count >= 5 else { return "\(t) net \(e.text)" }
            return "\(t) net #\(p[0]) \(p[1]) \(p[2]) \(p[3])ms \(p[4])"
        case "hang":
            let p = e.text.split(separator: " ", maxSplits: 1).map(String.init)
            let where_ = p.count > 1 ? p[1].components(separatedBy: " | ").first ?? "" : ""
            return "\(t) HANG main thread blocked \(p.first ?? "?")ms in \(where_)"
        default:
            return "\(t) \(e.kind) \(e.text)"
        }
    }

    static func describe(_ f: CrashReport.Frame) -> String {
        var s = "\(f.image)`\(f.symbol ?? "?")"
        if let offset = f.offset { s += " + \(offset)" }
        if let file = f.file { s += " (\(URL(fileURLWithPath: file).lastPathComponent)\(f.line.map { ":\($0)" } ?? ""))" }
        return s
    }

    /// A `backtrace_symbols` line in the app's own image: `3   MyApp   0x… symbol + 12`.
    static func appFrame(_ line: String, app: Flight) -> String? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 4 else { return nil }
        let image = String(parts[1])
        guard let name = app.executable, image == name || image == name + ".debug.dylib" else { return nil }
        return "\(image)`" + parts[3...].joined(separator: " ")
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds))s" }
        if seconds < 5400 { return "\(Int(seconds / 60)) min" }
        return "\(Int(seconds / 3600)) h"
    }

    /// One line for errors and `apvt status`.
    public static func short(_ flight: Flight) -> String {
        let ago = Int(Date().timeIntervalSince(flight.modified))
        return "\(flight.title) crashed \(CrashFormatter.duration(Double(ago))) ago: \(flight.cause)"
    }
}
