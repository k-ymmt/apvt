import Foundation

// What the agent records about the app's HTTP traffic and its logs, and the rules that change
// that traffic (`apvt net`, `apvt logs`). The agent records and applies rules; the host
// decides what is worth saying about them.

/// One request the app made through URLSession (or NSURLConnection), and what came back.
public struct NetExchange: Codable, Sendable {
    public var id: Int
    public var start: Date
    /// Milliseconds until the response ended or failed; nil while it is running.
    public var ms: Int?
    public var method: String
    public var url: String
    public var requestHeaders: [String: String]
    public var requestBody: NetBody?
    public var status: Int?
    public var responseHeaders: [String: String]?
    public var responseBody: NetBody?
    /// `NSURLErrorDomain -1009: The Internet connection appears to be offline.`
    public var error: String?
    /// The rule that answered or changed it, and how: `mock`, `fail`, `rewrite`, `delay`.
    public var rule: Int?
    public var ruleAction: String?

    public init(id: Int, start: Date, method: String, url: String, requestHeaders: [String: String], requestBody: NetBody?) {
        self.id = id
        self.start = start
        self.method = method
        self.url = url
        self.requestHeaders = requestHeaders
        self.requestBody = requestBody
    }

    public var finished: Bool { ms != nil }
    public var failed: Bool { error != nil }
    public var httpError: Bool { (status ?? 0) >= 400 }
}

/// A body, kept as text when it is text, cut at a limit.
public struct NetBody: Codable, Sendable {
    /// The whole body's size in bytes.
    public var size: Int
    public var contentType: String?
    /// UTF-8 text (nil: binary).
    public var text: String?
    /// The text stops before the body does.
    public var truncated: Bool

    public init(_ data: Data, contentType: String?, limit: Int) {
        size = data.count
        self.contentType = contentType
        let kept = data.prefix(limit)
        if let s = String(data: kept, encoding: .utf8) {
            text = s
        } else if data.count > limit, let s = String(data: kept.dropLast(1), encoding: .utf8) ?? String(data: kept.dropLast(2), encoding: .utf8) ?? String(data: kept.dropLast(3), encoding: .utf8) {
            // The cut fell inside a multi-byte character.
            text = s
        } else {
            text = nil
        }
        truncated = data.count > limit
    }
}

/// A rule the agent applies to matching requests, in the order the rules were added.
public struct NetRule: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        /// Answer without the network.
        case mock
        /// Fail with a URLError without the network.
        case fail
        /// Send it, then change the response (and/or the request before sending).
        case rewrite
    }

    public var id: Int
    public var action: Action
    /// Matched against the whole URL: a substring, a `*` wildcard pattern, or `re:<regex>`.
    public var url: String
    /// nil: any method.
    public var method: String?
    /// How many more requests it applies to; nil: all.
    public var times: Int?
    /// Milliseconds to wait before answering (any action).
    public var delayMs: Int?

    // mock / rewrite
    public var status: Int?
    public var headers: [String: String]?
    /// The whole response body (mock), or its replacement (rewrite).
    public var body: String?
    /// Edits to the JSON response body (`JSONEdit`): `items[0].title="Long title"`,
    /// `items[*].price=0`, `items+={"id":9}`, `-user.avatar`.
    public var jsonEdits: [String]?

    // rewrite: the request
    public var requestHeaders: [String: String]?

    // fail
    /// `offline`, `timeout`, `dns`, `refused`, `lost`, `cancelled`, `tls`, or an NSURLError code.
    public var error: String?

    public init(id: Int, action: Action, url: String, method: String? = nil) {
        self.id = id
        self.action = action
        self.url = url
        self.method = method
    }

    public func matches(method m: String, url u: String) -> Bool {
        if let method, method.uppercased() != m.uppercased() { return false }
        return NetRule.match(pattern: url, url: u)
    }

    public static func match(pattern: String, url: String) -> Bool {
        if pattern.hasPrefix("re:") {
            return url.range(of: String(pattern.dropFirst(3)), options: .regularExpression) != nil
        }
        if pattern.contains("*") {
            // `*` is any run of characters; the pattern may match anywhere unless anchored by
            // a scheme (`https://…`).
            var regex = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*")
            if pattern.contains("://") { regex = "^" + regex + "$" }
            return url.range(of: regex, options: .regularExpression) != nil
        }
        return url.contains(pattern)
    }

    /// The URLError code of `error`.
    public static func errorCode(_ name: String) -> Int? {
        switch name.lowercased() {
        case "offline", "not-connected": return -1009
        case "timeout", "timed-out": return -1001
        case "dns", "cannot-find-host": return -1003
        case "refused", "cannot-connect": return -1004
        case "lost", "connection-lost": return -1005
        case "cancelled": return -999
        case "tls", "secure-connection": return -1200
        case "bad-response": return -1011
        default: return Int(name)
        }
    }

    public static let errorNames = "offline, timeout, dns, refused, lost, cancelled, tls, bad-response or an NSURLError code"
}

/// The agent's answer to `net`.
public struct NetResponse: Codable, Sendable {
    public var ok: Bool
    public var exchanges: [NetExchange]
    public var rules: [NetRule]
    /// Requests recorded since launch (the list keeps only the latest).
    public var total: Int
    public var recording: Bool
    public var error: String?

    public init(exchanges: [NetExchange], rules: [NetRule], total: Int, recording: Bool, error: String? = nil) {
        ok = error == nil
        self.exchanges = exchanges
        self.rules = rules
        self.total = total
        self.recording = recording
        self.error = error
    }
}

/// What `net` asks for, as the request's `payload`.
public struct NetCommand: Codable, Sendable {
    /// `list`, `clear`, `add` (rule), `remove` (rule ids; empty: all), `record` (on/off).
    public var action: String
    public var rule: NetRule?
    /// add: several rules at once, in order (`apvt net replay`).
    public var rules: [NetRule]?
    public var ids: [Int]?
    public var on: Bool?
    /// list: only exchanges after this id.
    public var after: Int?

    public init(action: String, rule: NetRule? = nil, rules: [NetRule]? = nil, ids: [Int]? = nil, on: Bool? = nil, after: Int? = nil) {
        self.action = action
        self.rule = rule
        self.rules = rules
        self.ids = ids
        self.on = on
        self.after = after
    }
}

/// One line the app logged: `os_log` / `Logger` / `NSLog` (from the process's log store) or
/// what it wrote to stdout / stderr (`print`).
public struct LogLine: Codable, Sendable {
    public var date: Date
    /// `debug`, `info`, `notice`, `error`, `fault`; `stdout`, `stderr`.
    public var level: String
    public var subsystem: String?
    public var category: String?
    public var message: String

    public init(date: Date, level: String, subsystem: String? = nil, category: String? = nil, message: String) {
        self.date = date
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
    }

    public var isError: Bool { level == "error" || level == "fault" }
}

public struct LogsCommand: Codable, Sendable {
    /// Lines at or after this date (nil: since the app started).
    public var since: Date?
    /// Include Apple's frameworks (`com.apple.*` subsystems).
    public var system: Bool?

    public init(since: Date? = nil, system: Bool? = nil) {
        self.since = since
        self.system = system
    }
}

public struct LogsResponse: Codable, Sendable {
    public var ok: Bool
    public var lines: [LogLine]
    /// Why the log store could not be read (stdout / stderr lines are still there).
    public var storeError: String?
    public var startedAt: Date

    public init(lines: [LogLine], storeError: String?, startedAt: Date) {
        ok = true
        self.lines = lines
        self.storeError = storeError
        self.startedAt = startedAt
    }
}

/// Counts the agent adds to every snapshot, so `inspect` can mention a failed request or a
/// logged error without being asked.
public struct RuntimeSummary: Codable, Sendable {
    public var requests: Int
    public var failed: Int
    public var httpErrors: Int
    public var pending: Int
    public var rules: Int
    public var logErrors: Int
    /// Times the main thread did not answer for a second or more (agents from before 0.6: nil).
    public var hangs: Int?
    public var longestHangMs: Int?

    public init(requests: Int, failed: Int, httpErrors: Int, pending: Int, rules: Int, logErrors: Int,
                hangs: Int? = nil, longestHangMs: Int? = nil) {
        self.hangs = hangs
        self.longestHangMs = longestHangMs
        self.requests = requests
        self.failed = failed
        self.httpErrors = httpErrors
        self.pending = pending
        self.rules = rules
        self.logErrors = logErrors
    }
}
