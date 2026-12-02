import APVTCore
import APVTModel
import Foundation
import Testing

@Suite("apvt net and apvt logs: rules, JSON edits, output")
struct RuntimeTests {
    func edit(_ json: String, _ edits: String...) throws -> String {
        let data = try JSONEdit.apply(edits.map { try JSONEdit($0) }, to: Data(json.utf8))
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: sorted, as: UTF8.self)
    }

    @Test func jsonEditsSetAppendAndRemove() throws {
        let feed = #"{"items":[{"id":1,"title":"A"},{"id":2,"title":"B"}],"user":{"name":"Ann","avatar":"x"}}"#
        #expect(try edit(feed, #"items[0].title="Long""#) == #"{"items":[{"id":1,"title":"Long"},{"id":2,"title":"B"}],"user":{"avatar":"x","name":"Ann"}}"#)
        #expect(try edit(feed, "items[*].id=0", "-user.avatar") == #"{"items":[{"id":0,"title":"A"},{"id":0,"title":"B"}],"user":{"name":"Ann"}}"#)
        #expect(try edit(feed, #"items+={"id":3}"#, "-items[0]", "user=null") == #"{"items":[{"id":2,"title":"B"},{"id":3}],"user":null}"#)
        // A value that is not JSON is a string; a new key is created.
        #expect(try edit(#"{"a":1}"#, "b=hello world", "c.d=2") == #"{"a":1,"b":"hello world","c":{"d":2}}"#)
        #expect(try edit(#"{"a":1}"#, ".=[]") == "[]")
        #expect(try edit(#"{"a":[1,2,3]}"#, "a[-1]=9") == #"{"a":[1,2,9]}"#)
    }

    @Test func jsonEditsSayWhatIsWrong() throws {
        #expect(throws: JSONEdit.ParseError.self) { try JSONEdit("items[0].title") }
        #expect(throws: (any Error).self) { try edit(#"{"items":[]}"#, "items[3].title=x") }
        #expect(throws: (any Error).self) { try edit(#"{"a":1}"#, "-b") }
        #expect(throws: (any Error).self) { try edit("not json", "a=1") }
        do {
            _ = try edit(#"{"items":[1]}"#, "items[5]=0")
        } catch {
            #expect("\(error)".contains("out of range (1 elements)"))
        }
    }

    @Test func rulesMatchURLsAndMethods() {
        var rule = NetRule(id: 1, action: .mock, url: "/api/feed")
        #expect(rule.matches(method: "GET", url: "https://example.com/api/feed?page=2"))
        #expect(!rule.matches(method: "GET", url: "https://example.com/api/profile"))
        rule.method = "POST"
        #expect(!rule.matches(method: "GET", url: "https://example.com/api/feed"))
        #expect(rule.matches(method: "post", url: "https://example.com/api/feed"))
        #expect(NetRule.match(pattern: "*/api/*/items", url: "https://x.dev/api/v2/items"))
        #expect(NetRule.match(pattern: "https://x.dev/*", url: "https://x.dev/a"))
        #expect(!NetRule.match(pattern: "https://x.dev/*", url: "https://y.dev/https://x.dev/a"))
        #expect(NetRule.match(pattern: #"re:/items/\d+$"#, url: "https://x.dev/items/42"))
        #expect(!NetRule.match(pattern: #"re:/items/\d+$"#, url: "https://x.dev/items/42/reviews"))
        #expect(NetRule.errorCode("offline") == -1009 && NetRule.errorCode("-1001") == -1001 && NetRule.errorCode("nope") == nil)
    }

    @Test func bodiesKeepTextAndCutAtTheLimit() {
        let body = NetBody(Data("héllo wörld".utf8), contentType: "text/plain", limit: 2)
        // "h" + the first byte of "é": the cut falls inside a character and steps back.
        #expect(body.text == "h" && body.truncated && body.size == 13)
        #expect(NetBody(Data([0xff, 0xfe, 0x00]), contentType: nil, limit: 100).text == nil)
    }

    func exchange(_ id: Int, status: Int? = 200, error: String? = nil) -> NetExchange {
        var e = NetExchange(id: id, start: Date(timeIntervalSince1970: 0), method: "GET", url: "https://x.dev/api/\(id)",
                            requestHeaders: ["Authorization": "Bearer abcdefghijklmnop"], requestBody: nil)
        e.ms = 42
        e.status = error == nil ? status : nil
        e.error = error
        e.responseHeaders = ["Content-Type": "application/json"]
        e.responseBody = NetBody(Data(#"{"b":1,"a":[1,2]}"#.utf8), contentType: "application/json", limit: 1000)
        return e
    }

    @Test func theListSaysWhatFailed() {
        var mocked = exchange(3, status: 503)
        mocked.rule = 1
        mocked.ruleAction = "mock"
        let all = [exchange(1), exchange(2, error: "NSURLErrorDomain -1009: The Internet connection appears to be offline."), mocked]
        var rule = NetRule(id: 1, action: .mock, url: "/api/3")
        rule.status = 503
        rule.times = 2
        let text = NetFormatter.list(NetResponse(exchanges: all, rules: [rule], total: 3, recording: true), app: "App", shown: all, filtered: false)
        #expect(text.hasPrefix("App: 3 requests since launch · 1 failed · 1 HTTP error · 1 rule active"))
        #expect(text.contains("#1    GET    200 42ms 17B  https://x.dev/api/1"))
        #expect(text.contains("#2    GET    failed after 42ms (-1009: The Internet connection appears to be offline.)"))
        #expect(text.contains("[rule 1: mock]"))
        #expect(text.contains("  1 mock * /api/3 → 503 (2 more times)"))
        #expect(text.contains("next: apvt net show 3"))
    }

    @Test func showPrettyPrintsAndHidesSecrets() {
        let text = NetFormatter.show(exchange(1), bodyLines: 60, reveal: false)
        #expect(text.contains("  Authorization: Bearer a… (23 chars; --reveal shows it)"))
        #expect(text.contains("← 200 OK body 17B"))
        #expect(text.contains("    \"a\" : ["))
        #expect(NetFormatter.show(exchange(1), bodyLines: 60, reveal: true).contains("Bearer abcdefghijklmnop"))
        #expect(NetFormatter.show(exchange(1), bodyLines: 2, reveal: false).contains("more lines (--body-lines 0 shows all)"))
    }

    @Test func logsReadTimesAndLevels() throws {
        let now = Date(timeIntervalSince1970: 1000)
        #expect(LogFormatter.since("30s", now: now) == Date(timeIntervalSince1970: 970))
        #expect(LogFormatter.since("5m", now: now) == Date(timeIntervalSince1970: 700))
        #expect(LogFormatter.since("launch") == nil)
        #expect(LogFormatter.rank("fault") > LogFormatter.rank("error"))
        let start = Date(timeIntervalSince1970: 0)
        let text = LogFormatter.text([LogLine(date: Date(timeIntervalSince1970: 1.5), level: "error", subsystem: "dev.app", category: "net", message: "boom"),
                                      LogLine(date: Date(timeIntervalSince1970: 2), level: "stdout", message: "hi")],
                                     startedAt: start, total: 5, storeError: nil)
        #expect(text == "… 3 earlier lines (--last 0 shows all)\n+1.500s ERROR [dev.app/net] boom\n+2.000s out hi")
    }

    @Test func inspectMentionsFailedRequestsRulesAndLoggedErrors() throws {
        var snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: Fixture.url("sample-feed")))
        #expect(InspectReport(IndexedSnapshot(snapshot), issues: []).notes.allSatisfy { !$0.hasPrefix("network") && !$0.hasPrefix("logs") })
        snapshot.runtime = RuntimeSummary(requests: 5, failed: 1, httpErrors: 1, pending: 0, rules: 1, logErrors: 2)
        let notes = InspectReport(IndexedSnapshot(snapshot), issues: []).notes
        #expect(notes.contains("network: 2 of the app's requests failed or got a 4xx/5xx answer: apvt net --failed"))
        #expect(notes.contains("network: 1 apvt net rule is active, so some responses are mocked or changed: apvt net rules"))
        #expect(notes.contains("logs: the app logged 2 errors since launch: apvt logs --level error"))
    }

    @Test func runtimeAnswersKeepMilliseconds() throws {
        let line = LogLine(date: Date(timeIntervalSince1970: 1.234), level: "info", message: "x")
        let back = try AgentWire.runtimeDecoder().decode(LogLine.self, from: AgentWire.runtimeEncoder().encode(line))
        #expect(abs(back.date.timeIntervalSince1970 - 1.234) < 0.0005)
    }

    @Test func harSavesAndReplaysInOrder() throws {
        var first = exchange(1)
        first.url = "https://x.dev/api/feed?page=1"
        var second = exchange(2)
        second.url = first.url
        second.responseBody = NetBody(Data(#"{"page":2}"#.utf8), contentType: "application/json", limit: 1000)
        var image = exchange(3)
        image.url = "https://x.dev/a.png"
        image.responseBody = NetBody(Data([0xff, 0xd8, 0xff, 0x00]), contentType: "image/png", limit: 1000)
        let failed = exchange(4, error: "NSURLErrorDomain -1009: offline")
        let data = try HAR.encode([first, second, image, failed], reveal: false, version: "test")
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("(hidden by apvt; apvt net save --reveal keeps it)") && !text.contains("abcdefghijklmnop"))
        #expect(text.contains(#""name" : "page""#))

        let entries = try HAR.read(data)
        #expect(entries.count == 4)
        #expect(entries[2].skip != nil && entries[3].failed)
        let plan = HAR.plan(entries, only: nil, timing: true, strict: true)
        #expect(plan.urls == 2 && plan.skipped.count == 1)
        // The same URL twice: the first answer once, then the second from then on.
        #expect(plan.rules.map(\.times) == [1, nil, nil, nil])
        #expect(plan.rules[0].url == #"re:^https://x\.dev/api/feed\?page=1$"#)
        #expect(NetRule.match(pattern: plan.rules[0].url, url: first.url) && !NetRule.match(pattern: plan.rules[0].url, url: first.url + "0"))
        #expect(plan.rules[1].body == #"{"page":2}"# && plan.rules[1].delayMs == 42 && plan.rules[1].status == 200)
        #expect(plan.rules[2].action == .fail && plan.rules[3].url == "*" && plan.rules[3].error == "offline")
    }

    @Test func harFromABrowserOrAProxy() throws {
        let har = #"""
        {"log":{"version":"1.2","entries":[{"time":12.6,"request":{"method":"get","url":"https://api.dev/me"},
         "response":{"status":200,"headers":[{"name":":status","value":"200"},{"name":"Content-Type","value":"application/json"},
         {"name":"Content-Encoding","value":"gzip"},{"name":"Content-Length","value":"999"}],
         "content":{"size":11,"mimeType":"application/json","text":"eyJhIjogMX0=","encoding":"base64"}}}]}}
        """#
        let entries = try HAR.read(Data(har.utf8))
        #expect(entries.count == 1)
        let e = try #require(entries.first)
        #expect(e.method == "GET" && e.url == "https://api.dev/me" && e.status == 200 && e.ms == 13 && e.skip == nil && !e.failed)
        #expect(e.headers == ["Content-Type": "application/json"] && e.text == #"{"a": 1}"#)
        #expect(throws: HAR.ReadError.self) { try HAR.read(Data(#"{"a":1}"#.utf8)) }
    }

    @Test func aTapOnAToggleOrASwitchRowAimsAtTheSwitch() throws {
        func aim(_ s: IndexedSnapshot, _ ref: Int) -> Int? { Session.switchNode(for: s[ref], in: s)?.ref }
        // iOS: the SwiftUI Toggle in a Form row (identifier on the row), a UIKit row and its UISwitch.
        let settings = try Fixture.snapshot("settings")
        #expect(aim(settings, 28) == 38)
        let uikit = try Fixture.snapshot("uikit")
        #expect(aim(uikit, 34) == 36 && aim(uikit, 36) == 36)
        #expect(aim(uikit, 24) == nil && aim(uikit, 22) == nil)
        // macOS: SwiftUI's switch, an AppKit row holding an NSSwitch; a checkbox is clicked as it is.
        let mac = try Fixture.macSnapshot("settings")
        #expect(aim(mac, 23) == 23 && aim(mac, 33) == nil)
        let appkit = try Fixture.macSnapshot("appkit")
        #expect(aim(appkit, 25) == 28 && aim(appkit, 30) == nil && aim(appkit, 21) == nil)
        // A screen-sized container is never taken for a switch row.
        #expect(settings.entries.filter { $0.frame.height > 120 }.allSatisfy { Session.switchNode(for: $0, in: settings) == nil })
    }

    @Test func aTapThatLandsOnAnotherControlIsCalledOut() {
        #expect(Session.covered(identifier: "appkit-manage", hit: #"NSButton #appkit-upgrade "Upgrade""#))
        #expect(!Session.covered(identifier: "reload", hit: #"CellHostingView #reload"#))
        #expect(!Session.covered(identifier: "reload", hit: "CellHostingView<ModifiedContent<…>>"))
        #expect(!Session.covered(identifier: nil, hit: #"NSButton #x"#))
    }
}
