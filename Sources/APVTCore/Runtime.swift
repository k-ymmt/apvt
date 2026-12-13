import APVTModel
import Foundation

extension Session {
    /// Sends a `net` command to the app's agent (`apvt net …`).
    public static func net(_ target: Target, _ command: NetCommand) throws -> (NetResponse, RunningAgent) {
        let (data, agent) = try payloadRequest(target, cmd: "net", payload: command)
        guard let response = try? AgentWire.runtimeDecoder().decode(NetResponse.self, from: data) else {
            throw APVTError(.agent, "\(agent.title): the agent did not answer net", why: String(decoding: data.prefix(300), as: UTF8.self))
        }
        if let error = response.error {
            throw APVTError(.usage, "\(agent.title): \(error)", fix: error.contains("APVT_NET=0") ? ["relaunch the app without APVT_NET=0"] : [])
        }
        return (response, agent)
    }

    /// The app's log lines (`apvt logs`).
    public static func logs(_ target: Target, _ command: LogsCommand) throws -> (LogsResponse, RunningAgent) {
        let (data, agent) = try payloadRequest(target, cmd: "logs", payload: command)
        guard let response = try? AgentWire.runtimeDecoder().decode(LogsResponse.self, from: data) else {
            throw APVTError(.agent, "\(agent.title): the agent did not answer logs", why: String(decoding: data.prefix(300), as: UTF8.self))
        }
        return (response, agent)
    }

    static func payloadRequest<T: Encodable>(_ target: Target, cmd: String, payload: T) throws -> (Data, RunningAgent) {
        let connection = try connect(target)
        let text = String(decoding: try AgentWire.runtimeEncoder().encode(payload), as: UTF8.self)
        do {
            return (try connection.platform.rawRequest(AgentRequest(cmd: cmd, payload: text), to: connection.agent), connection.agent)
        } catch var error as APVTError {
            // An agent built before `net` / `logs` existed.
            if error.message.contains("unknown cmd") {
                error.message = "\(connection.agent.title) runs an agent from before apvt \(cmd)"
                error.fix = [connection.platform.rebuildAdvice]
            }
            throw error
        }
    }
}

/// What `apvt net` prints.
public enum NetFormatter {
    /// Header values shown only in part, so a token does not end up in an agent's transcript.
    static let secretHeaders: Set<String> = ["authorization", "cookie", "set-cookie", "proxy-authorization", "x-api-key"]

    public static func list(_ response: NetResponse, app: String, shown: [NetExchange], filtered: Bool) -> String {
        var lines: [String] = []
        let all = response.exchanges
        let failed = all.filter(\.failed).count
        let http = all.filter(\.httpError).count
        let running = all.filter { !$0.finished }.count
        var head = "\(app): \(response.total) request\(response.total == 1 ? "" : "s") since launch"
        if all.count < response.total { head += " (the last \(all.count) kept)" }
        var parts: [String] = []
        if failed > 0 { parts.append("\(failed) failed") }
        if http > 0 { parts.append("\(http) HTTP error\(http == 1 ? "" : "s")") }
        if running > 0 { parts.append("\(running) running") }
        if !response.rules.isEmpty { parts.append("\(response.rules.count) rule\(response.rules.count == 1 ? "" : "s") active") }
        if !response.recording { parts.append("recording off (apvt net record on)") }
        lines.append(([head] + parts).joined(separator: " · "))
        if shown.isEmpty {
            lines.append(filtered ? "no request matches" : "no requests yet (they are recorded from launch: apvt launch restarts the app)")
        }
        for e in shown { lines.append(line(e)) }
        if !response.rules.isEmpty {
            lines.append("rules:")
            lines += response.rules.map { "  " + describe($0) }
        }
        if let first = shown.last(where: { $0.failed || $0.httpError }) ?? shown.last {
            lines.append("next: apvt net show \(first.id)   # headers and bodies · apvt net mock <url> --json '…' · apvt net fail <url> --error offline")
        }
        return lines.joined(separator: "\n")
    }

    public static func line(_ e: NetExchange) -> String {
        let id = "#\(e.id)".padding(toLength: 5, withPad: " ", startingAt: 0)
        let method = e.method.padding(toLength: 6, withPad: " ", startingAt: 0)
        var s = "\(id) \(method)"
        if let error = e.error {
            s += " failed after \(e.ms ?? 0)ms (\(shortError(error)))"
        } else if let status = e.status, e.finished {
            s += " \(status) \(e.ms ?? 0)ms \(size(e.responseBody?.size ?? 0))"
        } else {
            s += " running \(Describe.number(Date().timeIntervalSince(e.start)))s"
        }
        s += "  \(e.url)"
        if let rule = e.rule { s += "  [rule \(rule): \(e.ruleAction ?? "")]" } else if let action = e.ruleAction { s += "  [\(action)]" }
        return s
    }

    /// `NSURLErrorDomain -1009: The Internet connection appears to be offline.` → `-1009 offline: The Internet …`
    static func shortError(_ error: String) -> String {
        error.replacingOccurrences(of: "NSURLErrorDomain ", with: "")
    }

    public static func size(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes)B" }
        if bytes < 1024 * 1024 { return "\(Describe.number(Double(bytes) / 1024))KB" }
        return "\(Describe.number(Double(bytes) / 1024 / 1024))MB"
    }

    public static func describe(_ rule: NetRule) -> String {
        var s = "\(rule.id) \(rule.action.rawValue) \(rule.method ?? "*") \(rule.url)"
        switch rule.action {
        case .mock:
            s += " → \(rule.status ?? 200)"
            if let body = rule.body { s += " \(size(body.utf8.count))" }
        case .fail:
            s += " → \(rule.error ?? "offline")"
        case .rewrite:
            var changes: [String] = []
            if let status = rule.status { changes.append("status \(status)") }
            if rule.body != nil { changes.append("body") }
            if let edits = rule.jsonEdits, !edits.isEmpty { changes.append(edits.joined(separator: " ")) }
            if let h = rule.headers, !h.isEmpty { changes.append("headers " + h.keys.sorted().joined(separator: ",")) }
            if let h = rule.requestHeaders, !h.isEmpty { changes.append("request headers " + h.keys.sorted().joined(separator: ",")) }
            s += " → " + (changes.isEmpty ? "unchanged" : changes.joined(separator: ", "))
        }
        if let ms = rule.delayMs { s += ", after \(ms)ms" }
        if let times = rule.times { s += " (\(times) more time\(times == 1 ? "" : "s"))" }
        return s
    }

    public static func show(_ e: NetExchange, bodyLines: Int, reveal: Bool) -> String {
        var lines: [String] = ["#\(e.id) \(e.method) \(e.url)"]
        var when = "started \(timestamp(e.start))"
        if let ms = e.ms { when += ", took \(ms)ms" }
        lines.append(when)
        if let rule = e.rule { lines.append("rule \(rule): \(e.ruleAction ?? "")") } else if let action = e.ruleAction { lines.append(action) }
        lines.append("→ request" + (e.requestBody.map { " body \(size($0.size))" } ?? ""))
        lines += headers(e.requestHeaders, reveal: reveal)
        if let body = e.requestBody { lines += self.body(body, limit: bodyLines) }
        if let error = e.error {
            lines.append("✗ failed: \(error)")
        } else if let status = e.status {
            lines.append("← \(status)\(reason(status).map { " \($0)" } ?? "")" + (e.responseBody.map { " body \(size($0.size))" } ?? ""))
            lines += headers(e.responseHeaders ?? [:], reveal: reveal)
            if let body = e.responseBody { lines += self.body(body, limit: bodyLines) }
        } else {
            lines.append("← no response yet")
        }
        return lines.joined(separator: "\n")
    }

    static func reason(_ status: Int) -> String? {
        let reasons = [200: "OK", 201: "Created", 204: "No Content", 301: "Moved Permanently", 302: "Found", 304: "Not Modified",
                       400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict",
                       422: "Unprocessable Content", 429: "Too Many Requests", 500: "Internal Server Error", 502: "Bad Gateway",
                       503: "Service Unavailable", 504: "Gateway Timeout"]
        return reasons[status]
    }

    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: date)
    }

    static func headers(_ headers: [String: String], reveal: Bool) -> [String] {
        headers.keys.sorted { $0.lowercased() < $1.lowercased() }.map { key in
            var value = headers[key] ?? ""
            if !reveal, secretHeaders.contains(key.lowercased()), value.count > 8 {
                value = String(value.prefix(8)) + "… (\(value.count) chars; --reveal shows it)"
            }
            return "  \(key): \(value)"
        }
    }

    static func body(_ body: NetBody, limit: Int) -> [String] {
        guard let text = body.text else { return ["  (binary, \(size(body.size))\(body.contentType.map { ", \($0)" } ?? ""))"] }
        var pretty = text
        if let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let out = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) {
            pretty = String(decoding: out, as: UTF8.self)
        }
        var lines = pretty.components(separatedBy: "\n").map { "  " + $0 }
        if limit > 0, lines.count > limit {
            let more = lines.count - limit
            lines = Array(lines.prefix(limit))
            lines.append("  … \(more) more lines (--body-lines 0 shows all)")
        }
        if body.truncated { lines.append("  … the body was \(size(body.size)); the agent keeps the first part") }
        return lines
    }
}

/// What `apvt logs` prints.
public enum LogFormatter {
    public static func text(_ lines: [LogLine], startedAt: Date, total: Int, storeError: String?) -> String {
        var out: [String] = []
        if let storeError { out.append("note: os_log / Logger lines are missing (the log store said: \(storeError)); print and stderr are here") }
        if total > lines.count { out.append("… \(total - lines.count) earlier lines (--last 0 shows all)") }
        for line in lines {
            let t = line.date.timeIntervalSince(startedAt)
            var s = "+" + String(format: "%.3f", t) + "s " + tag(line.level)
            if let sub = line.subsystem { s += " [\(sub)\(line.category.map { "/\($0)" } ?? "")]" }
            s += " " + line.message
            out.append(s)
        }
        if lines.isEmpty { out.append("no log lines" + (total > 0 ? " match" : " since the app started")) }
        return out.joined(separator: "\n")
    }

    static func tag(_ level: String) -> String {
        switch level {
        case "fault": return "FAULT"
        case "error": return "ERROR"
        case "stdout": return "out"
        case "stderr": return "err"
        default: return level
        }
    }

    /// `30s`, `5m`, `2h`, `launch`, or an ISO 8601 date.
    public static func since(_ text: String, now: Date = Date()) -> Date? {
        if text == "launch" { return nil }
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600]
        if let unit = text.last, let factor = units[unit], let n = Double(text.dropLast()) {
            return now.addingTimeInterval(-n * factor)
        }
        return ISO8601DateFormatter().date(from: text)
    }

    /// Levels at or above `minimum`: debug < info < default/notice < error < fault; stdout and
    /// stderr count as notice and error.
    public static func rank(_ level: String) -> Int {
        switch level {
        case "debug": return 0
        case "info": return 1
        case "stderr": return 2
        case "error", "hang": return 3
        case "fault": return 4
        default: return 2
        }
    }
}

extension RuntimeSummary {
    /// Notes for `inspect`: what the app's traffic and logs say that a screen cannot.
    public var notes: [String] {
        var notes: [String] = []
        let bad = failed + httpErrors
        if bad > 0 {
            notes.append("network: \(bad) of the app's requests failed or got a 4xx/5xx answer: apvt net --failed")
        }
        if pending > 0 { notes.append("network: \(pending) request\(pending == 1 ? " is" : "s are") still running (a screen may still be loading): apvt net") }
        if rules > 0 {
            notes.append("network: \(rules) apvt net rule\(rules == 1 ? " is" : "s are") active, so some responses are mocked or changed: apvt net rules")
        }
        if logErrors > 0 { notes.append("logs: the app logged \(logErrors) error\(logErrors == 1 ? "" : "s") since launch: apvt logs --level error") }
        if let hangs, hangs > 0 {
            let longest = String(format: "%.1f", Double(longestHangMs ?? 0) / 1000)
            notes.append("hangs: the main thread was blocked \(hangs == 1 ? "once" : "\(hangs) times") for a second or more (longest \(longest)s), where: apvt logs --level hang")
        }
        return notes
    }
}

extension Session {
    public struct TapReport: Sendable, Codable {
        public var node: String
        public var x: Double
        public var y: Double
        public var method: String
        public var hit: String?
        /// The tap landed on another control with its own identifier: something covers the node.
        public var covered: Bool = false
        /// Seconds until the screen settled after the tap; nil: it had not after the timeout.
        public var settledAfter: Double?
        /// The switch tapped (a toggle's switch, or the one switch in a row) and whether it was
        /// on before the tap and after the screen settled; nil: not known.
        public var switchNode: String?
        public var switchBefore: Bool?
        public var switchAfter: Bool?
        /// The modifier keys held (`⌘⇧`); nil: none.
        public var modifiers: String?
        /// macOS: the menu the tap opened, its items, and how to choose one.
        public var menu: String?
        /// What the tap may not have reached, said once.
        public var note: String?
        /// Why the tap most likely did nothing.
        public var warning: String?
    }

    /// How a tap is made beyond one plain press: modifier keys held, two clicks, the right button.
    public struct TapStyle: Sendable, Equatable {
        public var modifiers: [KeyCombo.Modifier] = []
        public var clicks = 1
        public var right = false
        public var isPlain: Bool { modifiers.isEmpty && clicks == 1 && !right }
        public init(modifiers: [KeyCombo.Modifier] = [], clicks: Int = 1, right: Bool = false) {
            self.modifiers = modifiers
            self.clicks = clicks
            self.right = right
        }
    }

    /// Node types that are a switch: SwiftUI's Toggle shows `Switch` (and a `UISwitch` /
    /// `PlatformSwitch` platform view), UIKit's `UISwitch`, AppKit's `NSSwitch`.
    static let switchTypes: Set<String> = ["Switch", "UISwitch", "NSSwitch", "PlatformSwitch"]

    /// The switch a tap on the node means, so the tap lands on it and not on the middle of the
    /// row (a toggle's label, which does not flip it): the node itself, the switch it is part
    /// of, or the one switch inside a toggle or a row (a row: at most 120 points high).
    public static func switchNode(for entry: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> IndexedSnapshot.Entry? {
        if switchTypes.contains(entry.node.type) { return entry }
        for ref in entry.ancestors.reversed().prefix(3) where switchTypes.contains(s[ref].node.type) { return s[ref] }
        guard entry.node.type == "Toggle" || entry.frame.height <= 120 else { return nil }
        var found: [IndexedSnapshot.Entry] = []
        func visit(_ ref: Int) {
            let e = s[ref]
            if switchTypes.contains(e.node.type) { found.append(e); return }
            e.childRefs.forEach(visit)
        }
        entry.childRefs.forEach(visit)
        return found.count == 1 ? found[0] : nil
    }

    /// iOS: the SwiftUI button, toggle or link a tap on the node means. It takes taps through
    /// gesture containers that a synthesized touch does not reach, and is pressed as VoiceOver
    /// presses it, in a list too. (A list row that is one button with the automatic style has
    /// no such node: selecting the cell, which a touch does, presses it.)
    public static func pressedThroughAccessibility(_ entry: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> Bool {
        guard s.snapshot.platform == Snapshot.iOSSimulator else { return false }
        let controls: Set<String> = ["Button", "Toggle", "Link", "NavigationLink", "Menu", "Stepper", "Picker"]
        let chain = [entry.ref] + entry.ancestors.reversed()
        return chain.lazy.map { s[$0] }.prefix(8).contains { $0.node.source == .swiftui && controls.contains($0.node.type) }
    }

    /// iOS: a SwiftUI tap gesture is what a tap on the node means: one on what it shows in its
    /// middle, on it or around it, with no control nearer. It only sees a touch that comes the
    /// way the hardware's do.
    /// `clicks` > 1: a control's own gesture too, as its press answers one tap.
    public static func reachesTapGesture(_ entry: IndexedSnapshot.Entry, in s: IndexedSnapshot, clicks: Int = 1) -> Bool {
        guard s.snapshot.platform == Snapshot.iOSSimulator else { return false }
        // Down to what is at the middle: an identifier set after .padding and .onTapGesture is on
        // the padding's node, the gesture on the text's.
        let frame = (entry.visibleFrame ?? entry.frame).intersection(s.snapshot.screen.bounds) ?? entry.frame
        let x = frame.x + frame.width / 2, y = frame.y + frame.height / 2
        var below: [IndexedSnapshot.Entry] = []
        while let child = (below.first ?? entry).childRefs.map({ s[$0] }).last(where: {
            $0.node.source == .swiftui && !$0.hidden && !$0.node.hasModifier("allowsHitTesting") && $0.frame.minX <= x && x <= $0.frame.maxX && $0.frame.minY <= y && y <= $0.frame.maxY
        }) { below.insert(child, at: 0) }
        for e in below + [entry] + entry.ancestors.reversed().map({ s[$0] }) {
            if e.node.source != .swiftui { return false }
            if e.node.role == .control { return clicks > 1 && e.node.has("tapGesture") }
            if e.node.has("tapGesture") { return true }
        }
        return false
    }

    /// iOS: what to say when the node got a synthesized touch (or its row was selected) although SwiftUI takes its taps
    /// through gestures such a touch does not reach; nil: nothing to say.
    public static func unreachedNote(_ entry: IndexedSnapshot.Entry, in s: IndexedSnapshot, requested: String?, method: String?) -> String? {
        guard s.snapshot.platform == Snapshot.iOSSimulator, let method, method.hasSuffix("touch") || method.hasSuffix("selection") else { return nil }
        if method == "touch", requested == "activate" {
            return "the app offers no accessibility element to press here, so the control got a synthesized touch, which SwiftUI's buttons do not see: it was most likely not pressed · apvt launch <app> turns accessibility on in the simulator and restarts the app"
        }
        if reachesTapGesture(entry, in: s) {
            let advice = requested == "gesture" ? "this iOS takes no touch events from the agent: make it a Button (better for VoiceOver too), or tap it in the simulator"
                : "a plain apvt tap runs it (no --fallback, no --modifiers)"
            return "the node's .onTapGesture does not see a synthesized touch or a row selection on iOS: it most likely did not run · \(advice)"
        }
        return nil
    }

    /// macOS: the window of a menu that was not open before the tap.
    public static func openedMenu(before: Snapshot, after: Snapshot) -> WindowInfo? {
        func menus(_ s: Snapshot) -> [WindowInfo] { ([s.window].compactMap { $0 } + (s.otherWindows ?? [])).filter { $0.kind == "menu" } }
        // The front one: a submenu opens over its menu.
        guard let front = menus(after).min(by: { $0.index < $1.index }) else { return nil }
        // Another menu in the place of an open one leaves their number as it was.
        let wasOpen = menus(before).contains {
            $0.x == front.x && $0.y == front.y && $0.width == front.width && $0.height == front.height
        }
        return menus(after).count > menus(before).count || !wasOpen ? front : nil
    }

    public static func menuItems(_ s: IndexedSnapshot) -> [IndexedSnapshot.Entry] {
        s.entries.filter { $0.node.type.hasSuffix("MenuItemView") && $0.node.label != nil && !$0.hidden }
    }

    /// `text=…` for exactly this text, quoted where the selector's own grammar needs it.
    static func textSelector(_ text: String) -> String {
        text.contains(",") ? "text=\"\(text)\"" : "text=\(text)"
    }

    static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func menuText(_ menu: WindowInfo, items: [IndexedSnapshot.Entry]) -> String {
        let names = items.prefix(12).map { e in
            let marks = [e.node.has("checked") ? "checked" : nil, e.node.has("disabled") ? "disabled" : nil].compactMap { $0 }
            return Describe.quoted(e.node.label ?? "") + (marks.isEmpty ? "" : " (\(marks.joined(separator: ", ")))")
        }
        let list = names.isEmpty ? "" : ": " + names.joined(separator: ", ") + (items.count > 12 ? ", …" : "")
        let example = items.first { !$0.node.has("disabled") }?.node.label ?? "<item>"
        return "a menu opened as window \(menu.index)\(list) · apvt tap \(shellQuoted(textSelector(example))) --window \(menu.index) · apvt key esc closes it"
    }

    /// A text SwiftUI did not lay out (0x0) inside a control a UIKit / AppKit view draws (a
    /// segmented Picker's options): the native view that draws that text inside the control,
    /// outermost first. nil when the node has a size, or nothing draws its text there.
    public static func drawnBy(_ entry: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> IndexedSnapshot.Entry? {
        guard entry.frame.width < 1 || entry.frame.height < 1, !entry.hidden,
              let text = entry.node.text?.string ?? entry.node.label, !text.isEmpty,
              let control = entry.controlAncestor.map({ s[$0] }), control.frame.width >= 1, control.frame.height >= 1
        else { return nil }
        let area = control.frame
        return s.entries.first { e in
            e.node.source.isNative && !e.hidden && e.frame.width >= 1 && e.frame.height >= 1
                && (e.node.label == text || e.node.text?.string == text)
                && area.contains(Rect(x: e.frame.midX, y: e.frame.midY, width: 0, height: 0), tolerance: 1)
        }
    }

    /// Whether the view hit carries an identifier other than the node's (`… #other …`).
    public static func covered(identifier: String?, hit: String?) -> Bool {
        guard let identifier, let hit, let range = hit.range(of: " #") else { return false }
        let other = hit[range.upperBound...].prefix { $0 != " " }
        return !other.isEmpty && other != identifier
    }

    /// Taps (clicks) the middle of the visible part of the one node `selector` matches
    /// (`apvt tap`), then waits for the screen to settle.
    public static func tap(_ target: Target, selector: NodeSelector, index: Int?, fallback: Bool, style: TapStyle = TapStyle(),
                           includeSystem: Bool = false) throws -> TapReport {
        let connection = try connect(target)
        let s = IndexedSnapshot(try connection.snapshot(window: target.window))
        if !style.isPlain {
            if fallback {
                throw APVTError(.usage, "--fallback presses without a touch or click, so it cannot hold modifiers, click twice or right-click",
                                fix: ["apvt tap \(selector)" + (style.modifiers.isEmpty ? "" : " --modifiers \(style.modifiers.map(\.name).joined(separator: ","))")])
            }
            if style.right, s.snapshot.platform != Snapshot.macOS {
                throw APVTError(.usage, "--right is a right click: macOS only", why: "a touch screen has no right button; a long press is what shows a context menu there")
            }
        }
        var matches = selector.select(in: s, includeSystem: includeSystem)
        // A node hidden itself or through an ancestor (a List's cell kept for reuse after its row
        // was removed), or scrolled away, is not one on screen: --index counts the ones that are,
        // when any are.
        let bounds = s.snapshot.screen.bounds
        func onScreen(_ e: IndexedSnapshot.Entry) -> Bool {
            let shown = Self.drawnBy(e, in: s) ?? e
            guard !shown.hidden, let visible = shown.drawnFrame?.intersection(bounds) else { return false }
            return visible.width >= 1 && visible.height >= 1
        }
        if matches.count > 1 {
            let shown = matches.filter(onScreen)
            if !shown.isEmpty, shown.count < matches.count { matches = shown }
        }
        var entry: IndexedSnapshot.Entry
        if let index {
            guard index >= 1, index <= matches.count else {
                throw APVTError(.usage, "\(selector) matches \(matches.count) node\(matches.count == 1 ? "" : "s"); there is no number \(index)")
            }
            entry = matches[index - 1]
        } else if matches.count == 1 {
            entry = matches[0]
        } else if matches.isEmpty {
            // An open menu is a window of its own: its items are not in the one looked at.
            if let menu = s.snapshot.otherWindows?.first(where: { $0.kind == "menu" }) {
                throw APVTError(.usage, "no node matches \(selector)", why: "a menu is open as window \(menu.index), and apvt looked in window \(s.snapshot.window?.index ?? 0)",
                                fix: ["apvt tap '\(selector)' --window \(menu.index)   # an item of the menu", "apvt tree --window \(menu.index)", "apvt key esc   # closes it"])
            }
            let system = selector.systemOnly(in: s)
            if !includeSystem, let first = system.first {
                throw APVTError(.usage, "no node of the app's matches \(selector)",
                                why: "\(system.count == 1 ? "a node" : "\(system.count) nodes") in system chrome or private views match\(system.count == 1 ? "es" : ""): \(Describe.node(first)) \(Describe.frame(first.frame))",
                                fix: ["apvt tap \(shellQuoted(selector.description)) --include-system", "apvt query \(shellQuoted(selector.description)) --include-system"])
            }
            throw APVTError(.usage, "no node matches \(selector)", fix: ["apvt query \(selector.isRef ? "type:Button" : "text:<part of its text>")   # find it", "apvt tree"])
        } else {
            // Many matches: when one is a control (or inside one), that is the one meant.
            let controls = matches.filter { $0.node.role == .control }
            if controls.count == 1 {
                entry = controls[0]
            } else if matches[0].node.source.isNative, matches[0].system || matches[0].internal,
                      matches.dropFirst().allSatisfy({ s.isAncestor(matches[0].ref, of: $0.ref) }) {
                // A private native view and what it draws itself with (a bar button, its label,
                // its image): one thing to tap.
                entry = matches[0]
            } else {
                throw APVTError(.usage, "\(selector) matches \(matches.count) nodes; say which",
                                fix: matches.prefix(6).map { "apvt tap @\($0.ref)   # \(Describe.node($0)) \(Describe.frame($0.frame))" } + ["or --index <n>"])
            }
        }
        if let standIn = Self.drawnBy(entry, in: s) { entry = standIn }
        guard let visible = entry.drawnFrame.flatMap({ $0.intersection(bounds) }), visible.width >= 1, visible.height >= 1, !entry.hidden else {
            throw APVTError(.usage, "\(Describe.node(entry)) \(Describe.frame(entry.frame)) is not visible on the \(s.snapshot.surfaceName)",
                            why: entry.hidden ? "it is hidden"
                                : entry.frame.width < 1 || entry.frame.height < 1 ? "it has no size: SwiftUI did not lay it out, and another view draws it"
                                : "it is outside the \(s.snapshot.surfaceName) or clipped or scrolled away",
                            fix: entry.frame.width < 1 || entry.frame.height < 1
                                ? ["apvt tree --all   # find the view that draws it, then apvt tap @<n>"]
                                : ["scroll it into view first (a swipe in the simulator, or a smaller --index)", "apvt query @\(entry.ref)"])
        }
        // A switch is tapped on the switch itself; on iOS it is flipped by the agent (a
        // synthesized touch does not flip one).
        var aim = visible
        var toggle = style.isPlain ? Self.switchNode(for: entry, in: s) : nil
        if let found = toggle {
            if let frame = found.drawnFrame.flatMap({ $0.intersection(bounds) }), frame.width >= 1, frame.height >= 1, !found.hidden {
                aim = frame
            } else {
                // Scrolled or clipped away: the tap is on the part of the row that shows.
                toggle = nil
            }
        }
        let x = aim.x + aim.width / 2, y = aim.y + aim.height / 2
        var request = AgentRequest(cmd: "tap", window: target.window)
        request.x = x
        request.y = y
        if fallback {
            request.method = "fallback"
        } else if toggle != nil, s.snapshot.platform == Snapshot.iOSSimulator {
            request.method = "switch"
        } else if style.modifiers.isEmpty, !style.right, Self.reachesTapGesture(entry, in: s, clicks: style.clicks) {
            request.method = "gesture"
        } else if style.isPlain, Self.pressedThroughAccessibility(entry, in: s) {
            request.method = "activate"
        } else if !style.isPlain {
            // Modifiers and clicks need a real touch or click: never focus or accessibility.
            request.method = "touch"
        }
        if !style.modifiers.isEmpty { request.modifiers = style.modifiers.map(\.rawValue) }
        if style.clicks > 1 { request.clicks = style.clicks }
        if style.right { request.button = "right" }
        let data: Data
        do {
            data = try connection.platform.rawRequest(request, to: connection.agent)
        } catch var error as APVTError {
            if error.message.contains("unknown cmd") {
                error.message = "\(connection.agent.title) runs an agent from before apvt tap"
                error.fix = [connection.platform.rebuildAdvice]
            }
            throw error
        }
        guard let response = try? JSONDecoder().decode(AgentTapResponse.self, from: data) else {
            if !connection.platform.ping(connection.agent, timeout: 2) {
                throw Session.stoppedAnswering(connection.agent, after: "the tap", why: "the app most likely crashed or froze in the code the tap ran")
            }
            throw APVTError(.agent, "\(connection.agent.title): the agent did not tap", why: String(decoding: data.prefix(300), as: UTF8.self))
        }
        guard response.ok else {
            throw APVTError(.agent, "\(connection.agent.title): \(response.error ?? "the tap failed")", why: response.hit.map { "under the point: \($0)" },
                            fix: fallback ? [] : ["apvt tap \(selector) --fallback   # without a synthesized touch"])
        }
        Thread.sleep(forTimeInterval: 0.1)
        var settledAfter: Double?
        var after: Snapshot?
        if connection.platform.ping(connection.agent, timeout: 3) {
            if let settled = try? settled(connection, window: target.window, timeout: 5) {
                if settled.settled { settledAfter = settled.seconds }
                after = settled.snapshot.snapshot
            }
        } else {
            throw Session.stoppedAnswering(connection.agent, after: "the tap on \(Describe.node(entry))",
                                           why: "the app most likely crashed or froze in the code the tap ran")
        }
        var report = TapReport(node: Describe.node(entry), x: x, y: y, method: response.method ?? "?", hit: response.hit, settledAfter: settledAfter)
        if let menu = after.flatMap({ Self.openedMenu(before: s.snapshot, after: $0) }) {
            let items = (try? connection.snapshot(window: String(menu.index))).map { Self.menuItems(IndexedSnapshot($0)) } ?? []
            report.menu = Self.menuText(menu, items: items)
        }
        report.covered = toggle == nil && Self.covered(identifier: entry.node.identifier, hit: response.hit)
        if !style.modifiers.isEmpty { report.modifiers = style.modifiers.map(\.symbol).joined() }
        if style.clicks > 1, s.snapshot.platform == Snapshot.iOSSimulator, entry.node.source == .swiftui, response.method?.hasSuffix("touch") == true,
           !entry.ancestors.contains(where: { s[$0].node.type.contains("Cell") }) {
            report.note = "SwiftUI's onTapGesture(count: 2) outside a list does not see synthesized touches (UIKit gesture recognizers do); check that it counted"
        }
        if toggle == nil, let warning = Self.unreachedNote(entry, in: s, requested: request.method, method: response.method) { report.warning = warning }
        if toggle != nil || response.switchOn != nil {
            report.switchNode = toggle.map { Describe.node($0) }
            report.switchBefore = response.switchOn
            var probe = request
            probe.method = "state"
            if let data = try? connection.platform.rawRequest(probe, to: connection.agent),
               let state = try? JSONDecoder().decode(AgentTapResponse.self, from: data) {
                report.switchAfter = state.switchOn
            }
        }
        return report
    }
}

extension Session {
    /// One key of `apvt key`: how it went in, where to, and what has focus afterwards.
    public struct KeyReport: Sendable, Codable {
        public var key: String
        public var symbol: String
        public var method: String
        public var receiver: String?
        public var focusedBefore: String?
        public var focusedAfter: String?
        /// The focused text field's or view's text afterwards.
        public var value: String?
    }

    public struct KeysReport: Sendable, Codable {
        public var keys: [KeyReport]
        /// Seconds until the screen settled after the last key; nil: not within 5 s.
        public var settledAfter: Double?
    }

    /// Presses keys one after another in the app (`apvt key`), then waits for the screen to
    /// settle. `direct`: iOS, run the key command or text edit without a keyboard event.
    public static func key(_ target: Target, keys: [KeyCombo], direct: Bool = false) throws -> KeysReport {
        let connection = try connect(target)
        let (platform, agent) = (connection.platform, connection.agent)
        var reports: [KeyReport] = []
        for combo in keys {
            var request = AgentRequest(cmd: "key", window: target.window)
            request.key = combo.description
            if direct { request.method = "keycommand" }
            let data: Data
            do {
                data = try platform.rawRequest(request, to: agent)
            } catch var error as APVTError {
                if error.message.contains("unknown cmd") {
                    error.message = "\(agent.title) runs an agent from before apvt key"
                    error.fix = [platform.rebuildAdvice]
                } else {
                    error.message = "\(agent.title): \(error.message.replacingOccurrences(of: "the agent refused key: ", with: ""))"
                }
                throw error
            }
            guard let response = try? JSONDecoder().decode(AgentKeyResponse.self, from: data) else {
                if !platform.ping(agent, timeout: 2) {
                    throw Session.stoppedAnswering(agent, after: "the key \(combo)", why: "the app most likely crashed or froze in the code the key ran")
                }
                throw APVTError(.agent, "\(agent.title): the agent did not press \(combo)", why: String(decoding: data.prefix(300), as: UTF8.self))
            }
            guard response.ok else {
                var fix: [String] = []
                if !direct, platform.id == Snapshot.iOSSimulator { fix.append("apvt key \(combo) --direct   # the key command or text edit, without a keyboard event") }
                fix.append("apvt tap <the view that should take the key>   # give it the focus first")
                throw APVTError(.agent, "\(agent.title): \(response.error ?? "the key failed")", why: response.focused.map { "focused: \($0)" }, fix: fix)
            }
            var report = KeyReport(key: combo.description, symbol: combo.symbol, method: response.method ?? "?", receiver: response.receiver,
                                   focusedBefore: response.focused, focusedAfter: nil, value: response.value)
            // The app handles the key after the agent answers: let it, then ask what has focus.
            Thread.sleep(forTimeInterval: 0.25)
            guard platform.ping(agent, timeout: 3) else {
                throw Session.stoppedAnswering(agent, after: "the key \(combo)", why: "the app most likely crashed or froze in the code the key ran")
            }
            var probe = request
            probe.method = "state"
            if let data = try? platform.rawRequest(probe, to: agent), let state = try? JSONDecoder().decode(AgentKeyResponse.self, from: data), state.ok {
                report.focusedAfter = state.focused
                report.value = state.value ?? report.value
            }
            reports.append(report)
        }
        var settledAfter: Double?
        if let settled = try? settled(connection, window: target.window, timeout: 5), settled.settled { settledAfter = settled.seconds }
        return KeysReport(keys: reports, settledAfter: settledAfter)
    }
}


extension Session {
    /// `apvt shake`: how the shake was sent, where UIKit sends it, and which handlers got it.
    public struct ShakeReport: Sendable, Codable {
        /// `simulator` (`simctl notify_post`, as Device › Shake) or `direct` (sent in the app by the agent).
        public var method: String
        public var target: String?
        /// `first responder`, or `window` when nothing in the key window is first responder.
        public var targetKind: String?
        /// The first responder after the shake, when it is not the one watched before it.
        public var targetAfter: String?
        public var chain: [String]
        /// The responders on the chain that override motionBegan / motionEnded, before the shake.
        public var handlers: [AgentShakeResponse.Handler]
        /// What they got.
        public var delivered: [AgentShakeResponse.Delivery]
        public var settledAfter: Double?

        /// The deliveries to the app's own code (not UIKit's or another system framework's).
        public var appDeliveries: [AgentShakeResponse.Delivery] { delivered.filter { !Self.isSystem($0.image) } }
        public var appHandlers: [AgentShakeResponse.Handler] { handlers.filter { !Self.isSystem($0.image) } }

        /// A binary of the OS (the simulator runtime's or the Mac's), not of the app.
        public static func isSystem(_ image: String) -> Bool {
            image == "?" || image.contains("/System/Library/") || image.hasPrefix("/usr/lib/") || image.contains(".simruntime/")
        }

        public init(method: String, target: String?, targetKind: String? = nil, chain: [String], handlers: [AgentShakeResponse.Handler],
                    delivered: [AgentShakeResponse.Delivery], settledAfter: Double?) {
            self.method = method
            self.target = target
            self.targetKind = targetKind
            self.chain = chain
            self.handlers = handlers
            self.delivered = delivered
            self.settledAfter = settledAfter
        }
    }

    /// Shakes the device (iOS Simulator), watches which motion handlers of the app get it, then
    /// waits for the screen to settle. `direct`: the agent sends the shake inside the app
    /// instead of the simulator.
    public static func shake(_ target: Target, direct: Bool = false) throws -> ShakeReport {
        let connection = try connect(target)
        let (platform, agent) = (connection.platform, connection.agent)
        guard platform.id == Snapshot.iOSSimulator else {
            try platform.shakeDevice(of: agent)   // throws the platform's own usage error
            throw APVTError(.usage, "apvt shake is for apps in the iOS Simulator")
        }
        func ask(_ method: String) throws -> AgentShakeResponse {
            var request = AgentRequest(cmd: "shake")
            request.method = method
            let data: Data
            do {
                data = try platform.rawRequest(request, to: agent)
            } catch var error as APVTError {
                if error.message.contains("unknown cmd") {
                    error.message = "\(agent.title) runs an agent from before apvt shake"
                    error.fix = [platform.rebuildAdvice]
                } else {
                    error.message = "\(agent.title): \(error.message.replacingOccurrences(of: "the agent refused shake: ", with: ""))"
                }
                throw error
            }
            guard let response = try? JSONDecoder().decode(AgentShakeResponse.self, from: data) else {
                if !platform.ping(agent, timeout: 2) {
                    throw Session.stoppedAnswering(agent, after: "the shake", why: "the app most likely crashed or froze in the code the shake ran")
                }
                throw APVTError(.agent, "\(agent.title): the agent did not answer the shake", why: String(decoding: data.prefix(300), as: UTF8.self))
            }
            guard response.ok else { throw APVTError(.agent, "\(agent.title): \(response.error ?? "the shake failed")") }
            return response
        }
        // Right after a launch the screen is still coming up, and its first responder with it.
        if Date().timeIntervalSince(agent.startedAt) < 10 { _ = try? settled(connection, window: target.window, timeout: 3) }
        let observed = try ask("observe")
        if direct {
            _ = try ask("direct")
        } else {
            try platform.shakeDevice(of: agent)
        }
        // The app handles the shake after the notification or the agent's answer: wait for a
        // motionEnded (or for nothing, when no handler is there to see one).
        var delivered: [AgentShakeResponse.Delivery] = []
        var targetAfter: String?
        let deadline = Date().addingTimeInterval(observed.handlers?.isEmpty == false ? 1.5 : 0.6)
        repeat {
            Thread.sleep(forTimeInterval: 0.15)
            guard platform.ping(agent, timeout: 3) else {
                throw Session.stoppedAnswering(agent, after: "the shake", why: "the app most likely crashed or froze in its shake handler")
            }
            let result = try ask("result")
            delivered = result.delivered ?? []
            targetAfter = result.target
        } while !delivered.contains(where: { $0.phase == "ended" }) && Date() < deadline
        var settledAfter: Double?
        if let settled = try? settled(connection, window: target.window, timeout: 5), settled.settled { settledAfter = settled.seconds }
        var report = ShakeReport(method: direct ? "direct" : "simulator", target: observed.target, targetKind: observed.method, chain: observed.chain ?? [],
                                 handlers: observed.handlers ?? [], delivered: delivered, settledAfter: settledAfter)
        if let targetAfter, targetAfter != observed.target { report.targetAfter = targetAfter }
        return report
    }
}
