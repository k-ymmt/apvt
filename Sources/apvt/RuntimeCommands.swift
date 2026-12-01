import APVTCore
import APVTModel
import ArgumentParser
import Foundation

// MARK: - net

struct Net: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "net",
        abstract: "The app's HTTP requests, and rules that mock, fail or rewrite them.",
        discussion: """
        The agent records every URLSession request from launch (not background sessions or \
        WebSockets). Rules apply to the requests made after them, in the order added, and are \
        kept across relaunches of the app until removed:
          apvt net                            requests: #id method status time size url
          apvt net show 12                    one request: headers and bodies
          apvt net mock '*/api/profile' --json '{"name":"A very long name"}'
          apvt net rewrite /api/items --set 'items[0].title="Long title"'
          apvt net fail /api/feed --error offline --times 1
          apvt net rules · apvt net remove 2 · apvt net remove (all)
        A URL pattern is a substring of the URL, a pattern with * wildcards, or re:<regex>. \
        After adding a rule, make the app send the request again (pull to refresh, navigate, \
        or apvt launch to restart it) and look: apvt inspect, apvt screenshot. \
        APVT_NET=0 in the app's environment keeps the agent out of its network.
        """,
        subcommands: [List.self, Show.self, Mock.self, Fail.self, Rewrite.self, Rules.self, Remove.self, Clear.self, Record.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "The requests the app made, oldest first.")
        @Flag(help: "Only failed requests and 4xx/5xx answers.")
        var failed = false
        @Option(help: ArgumentHelp("Only URLs containing this text.", valueName: "text"))
        var grep: String?
        @Option(help: ArgumentHelp("Only requests after this id (what is new since you last looked).", valueName: "id"))
        var after: Int?
        @Option(help: ArgumentHelp("Show the last N (0: all).", valueName: "N"))
        var last = 30
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let (response, agent) = try Session.net(target.target, NetCommand(action: "list", after: after))
                var shown = response.exchanges
                if failed { shown = shown.filter { $0.failed || $0.httpError } }
                if let grep { shown = shown.filter { $0.url.localizedCaseInsensitiveContains(grep) } }
                let filtered = failed || grep != nil || after != nil
                if last > 0, shown.count > last { shown = Array(shown.suffix(last)) }
                if output.json { printJSON(shown); return 0 }
                print(NetFormatter.list(response, app: agent.title, shown: shown, filtered: filtered))
                return 0
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "One request: its headers and bodies (JSON pretty-printed).")
        @Argument(help: "The request's id (#12 or 12), or `last`.")
        var id: String
        @Option(help: ArgumentHelp("Lines of each body to print (0: all).", valueName: "N"))
        var bodyLines = 60
        @Flag(help: "Print Authorization, Cookie and API key headers in full.")
        var reveal = false
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let (response, agent) = try Session.net(target.target, NetCommand(action: "list"))
                let exchange: NetExchange?
                if id == "last" {
                    exchange = response.exchanges.last
                } else if let n = Int(id.trimmingCharacters(in: CharacterSet(charactersIn: "#@"))) {
                    exchange = response.exchanges.first { $0.id == n }
                } else {
                    throw APVTError(.usage, "\"\(id)\" is not a request id", fix: ["apvt net   # lists them: #12 GET 200 …"])
                }
                guard let exchange else {
                    throw APVTError(.usage, "\(agent.title) has no request \(id)",
                                    why: response.exchanges.isEmpty ? "no requests are recorded" : "the agent keeps the last \(response.exchanges.count): #\(response.exchanges.first!.id)–#\(response.exchanges.last!.id)",
                                    fix: ["apvt net"])
                }
                if output.json { printJSON(exchange); return 0 }
                print(NetFormatter.show(exchange, bodyLines: bodyLines, reveal: reveal))
                return 0
            }
        }
    }

    /// What every rule takes.
    struct RuleOptions: ParsableArguments {
        @Argument(help: "The URL pattern: a substring, a pattern with * wildcards, or re:<regex>.")
        var url: String
        @Option(help: ArgumentHelp("Only this HTTP method.", valueName: "GET|POST|…"))
        var method: String?
        @Option(help: ArgumentHelp("Apply to the next N requests only, then remove the rule.", valueName: "N"))
        var times: Int?
        @Option(help: ArgumentHelp("Wait this many milliseconds before answering (loading states).", valueName: "ms"))
        var delay: Int?

        func rule(_ action: NetRule.Action) -> NetRule {
            var rule = NetRule(id: 0, action: action, url: url, method: method?.uppercased())
            rule.times = times
            rule.delayMs = delay
            return rule
        }
    }

    /// The response a rule gives or changes.
    struct BodyOptions: ParsableArguments {
        @Option(help: ArgumentHelp("The HTTP status.", valueName: "code"))
        var status: Int?
        @Option(help: ArgumentHelp("The body, as JSON (checked).", valueName: "json"))
        var json: String?
        @Option(help: ArgumentHelp("The body, as text.", valueName: "text"))
        var body: String?
        @Option(help: ArgumentHelp("The body, from a file.", valueName: "file"))
        var bodyFile: String?
        @Option(name: .customLong("set"), help: ArgumentHelp("Edit the JSON body: path=value, path+=value (append), -path (remove). Repeatable.", valueName: "edit"))
        var edits: [String] = []
        @Option(help: ArgumentHelp("A response header, \"Name: value\". Repeatable.", valueName: "header"))
        var header: [String] = []

        func apply(to rule: inout NetRule) throws {
            rule.status = status
            let given = [json, body, bodyFile].compactMap { $0 }
            guard given.count <= 1 else { throw APVTError(.usage, "give one of --json, --body, --body-file") }
            if let json {
                guard (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])) != nil else {
                    throw APVTError(.usage, "--json is not valid JSON", why: json.count > 120 ? String(json.prefix(120)) + "…" : json,
                                    fix: ["quote it for the shell: --json '{\"name\":\"Ann\"}'", "or --body-file response.json"])
                }
                rule.body = json
                rule.headers = ["Content-Type": "application/json"]
            }
            if let body { rule.body = body }
            if let bodyFile {
                guard let data = FileManager.default.contents(atPath: bodyFile) else {
                    throw APVTError(.io, "cannot read \(bodyFile)")
                }
                rule.body = String(decoding: data, as: UTF8.self)
                if bodyFile.hasSuffix(".json") { rule.headers = ["Content-Type": "application/json"] }
            }
            if !edits.isEmpty {
                for edit in edits {
                    do { _ = try JSONEdit(edit) } catch {
                        throw APVTError(.usage, "--set \(edit): \(error)", fix: ["--set 'items[0].title=\"Long\"' · --set 'items[*].price=0' · --set 'items+={\"id\":9}' · --set -user.avatar"])
                    }
                }
                rule.jsonEdits = edits
            }
            let headers = try parseHeaders(header)
            if !headers.isEmpty { rule.headers = (rule.headers ?? [:]).merging(headers) { _, new in new } }
        }
    }

    struct Mock: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "mock", abstract: "Answer matching requests without the network.",
            discussion: "Default: status 200 and an empty body. --set edits the --json / --body-file body.")
        @OptionGroup var rule: RuleOptions
        @OptionGroup var response: BodyOptions
        @OptionGroup var target: TargetOptions

        func run() throws {
            var r = rule.rule(.mock)
            try response.apply(to: &r)
            try addRule(r, target: target, json: false)
        }
    }

    struct Fail: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "fail", abstract: "Fail matching requests with a URLError, as a bad network would.")
        @OptionGroup var rule: RuleOptions
        @Option(help: ArgumentHelp("The error: \(NetRule.errorNames).", valueName: "error"))
        var error = "offline"
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            guard NetRule.errorCode(error) != nil else {
                throw APVTError(.usage, "unknown error \"\(error)\"", fix: ["--error " + NetRule.errorNames])
            }
            var r = rule.rule(.fail)
            r.error = error
            try addRule(r, target: target, json: output.json)
        }
    }

    struct Rewrite: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rewrite", abstract: "Send matching requests, then change what comes back (or what goes out).",
            discussion: """
            --set edits the real JSON response: long texts, empty lists, nulls, many items:
              apvt net rewrite /api/feed --set 'items[*].title="A title long enough to need two lines"'
              apvt net rewrite /api/feed --set 'items=[]'
            --request-header changes the request before it is sent.
            """)
        @OptionGroup var rule: RuleOptions
        @OptionGroup var response: BodyOptions
        @Option(help: ArgumentHelp("A request header to set, \"Name: value\". Repeatable.", valueName: "header"))
        var requestHeader: [String] = []
        @OptionGroup var target: TargetOptions

        func run() throws {
            var r = rule.rule(.rewrite)
            try response.apply(to: &r)
            let headers = try parseHeaders(requestHeader)
            if !headers.isEmpty { r.requestHeaders = headers }
            guard r.status != nil || r.body != nil || r.jsonEdits != nil || r.headers != nil || r.requestHeaders != nil || r.delayMs != nil else {
                throw APVTError(.usage, "rewrite: nothing to change", fix: ["--set path=value · --status 500 · --header 'Name: value' · --request-header 'Name: value' · --delay ms"])
            }
            try addRule(r, target: target, json: false)
        }
    }

    struct Rules: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rules", abstract: "The active rules.")
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let (response, agent) = try Session.net(target.target, NetCommand(action: "list"))
                if output.json { printJSON(response.rules); return 0 }
                if response.rules.isEmpty { print("\(agent.title): no rules"); return 0 }
                print("\(agent.title): \(response.rules.count) rule\(response.rules.count == 1 ? "" : "s"), first match wins:")
                for rule in response.rules { print("  " + NetFormatter.describe(rule)) }
                return 0
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove rules by id; with no id, all of them.", aliases: ["rm", "unmock"])
        @Argument(help: "Rule ids (apvt net rules lists them).")
        var ids: [Int] = []
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let (response, agent) = try Session.net(target.target, NetCommand(action: "remove", ids: ids))
                if output.json { printJSON(response.rules); return 0 }
                print("\(agent.title): \(ids.isEmpty ? "all rules removed" : "removed rule \(ids.map(String.init).joined(separator: ", "))"); \(response.rules.count) left")
                return 0
            }
        }
    }

    struct Clear: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "clear", abstract: "Forget the recorded requests (ids keep counting).")
        @OptionGroup var target: TargetOptions

        func run() throws {
            try apvt.run(json: false) {
                let (response, agent) = try Session.net(target.target, NetCommand(action: "clear"))
                print("\(agent.title): cleared; the next request is #\(response.total + 1)")
                return 0
            }
        }
    }

    struct Record: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "record", abstract: "Turn recording on or off (rules apply either way).")
        @Argument(help: "on or off")
        var state: String
        @OptionGroup var target: TargetOptions

        func run() throws {
            try apvt.run(json: false) {
                guard ["on", "off"].contains(state) else { throw APVTError(.usage, "record on|off") }
                let (_, agent) = try Session.net(target.target, NetCommand(action: "record", on: state == "on"))
                print("\(agent.title): recording \(state)")
                return 0
            }
        }
    }
}

private func parseHeaders(_ list: [String]) throws -> [String: String] {
    var out: [String: String] = [:]
    for h in list {
        guard let colon = h.firstIndex(of: ":") else { throw APVTError(.usage, "header \"\(h)\" is not \"Name: value\"") }
        out[h[..<colon].trimmingCharacters(in: .whitespaces)] = h[h.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    return out
}

private func addRule(_ rule: NetRule, target: TargetOptions, json: Bool) throws {
    try apvt.run(json: json) {
        let (response, agent) = try Session.net(target.target, NetCommand(action: "add", rule: rule))
        let added = response.rules.last!
        if json { printJSON(added); return 0 }
        print("\(agent.title): rule \(NetFormatter.describe(added))")
        print("applies to requests made from now on, and after a relaunch, until: apvt net remove \(added.id)")
        print("next: make the app send it again (refresh, navigate, or apvt launch), then apvt net --after \(response.total) · apvt inspect")
        return 0
    }
}

// MARK: - logs

struct Logs: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "What the app logged: os_log / Logger / NSLog, and print / stderr.",
        discussion: """
        From the app's start (or --since), oldest first, times relative to the start:
          +1.204s ERROR [com.example.app/network] decoding failed: keyNotFound(\"id\")
          +1.310s out loaded 12 items          (print)
        Apple's frameworks are left out unless --system.
        """
    )

    @Option(help: ArgumentHelp("From when: 30s, 5m, 2h (ago), an ISO 8601 date, or launch.", valueName: "when"))
    var since = "launch"
    @Option(help: ArgumentHelp("At least this level: debug, info, notice, error, fault.", valueName: "level"))
    var level: String?
    @Option(help: ArgumentHelp("Only lines containing this text (any case).", valueName: "text"))
    var grep: String?
    @Option(help: ArgumentHelp("Print the last N lines (0: all).", valueName: "N"))
    var last = 80
    @Flag(help: "Include lines from Apple's frameworks (com.apple.* subsystems).")
    var system = false
    @OptionGroup var target: TargetOptions
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            guard since == "launch" || LogFormatter.since(since) != nil else {
                throw APVTError(.usage, "--since \(since): not a time", fix: ["--since 30s · --since 5m · --since launch · --since 2026-12-02T10:00:00Z"])
            }
            let minimum = try level.map { name -> Int in
                guard ["debug", "info", "notice", "default", "error", "fault"].contains(name) else {
                    throw APVTError(.usage, "--level \(name): debug, info, notice, error or fault")
                }
                return LogFormatter.rank(name)
            }
            let (response, agent) = try Session.logs(target.target, LogsCommand(since: LogFormatter.since(since), system: system))
            var lines = response.lines
            if let minimum { lines = lines.filter { LogFormatter.rank($0.level) >= minimum } }
            if let grep { lines = lines.filter { $0.message.localizedCaseInsensitiveContains(grep) || ($0.subsystem ?? "").localizedCaseInsensitiveContains(grep) } }
            let total = lines.count
            if last > 0, lines.count > last { lines = Array(lines.suffix(last)) }
            if output.json { printJSON(lines); return 0 }
            print("\(agent.title), started \(NetFormatterBridge.timestamp(response.startedAt))")
            print(LogFormatter.text(lines, startedAt: response.startedAt, total: total, storeError: response.storeError))
            return 0
        }
    }
}

enum NetFormatterBridge {
    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
