import APVTCore
import APVTModel
import Foundation
import Testing

/// `perf-mac-sample.json` and `perf-sample.json` were recorded on the perf screen of
/// Examples/APVTMacSample (macOS 27.0) and Examples/APVTSample (iPhone 18 Pro, iOS 27.2):
///
///     apvt launch <App.app> -- -screen perf
///     apvt perf --save Tests/APVTCoreTests/Fixtures/perf-<mac-sample|sample>.json
///
/// They hold type names, counts and row numbers only (no values of the app's data).
/// `apvt perf report <file>` prints one. "same" was exact on macOS; in the simulator it was
/// 100% in this recording but 88% in another (its change counts are approximate).
@Suite("apvt perf: aggregation, findings, output")
struct PerfTests {
    static func response(_ name: String) throws -> PerfResponse {
        try AgentWire.runtimeDecoder().decode(PerfResponse.self, from: Data(contentsOf: Fixture.url(name)))
    }

    static func report(_ name: String, all: Bool = false) throws -> PerfReport {
        PerfAnalysis.report(try response(name), app: "APVTSample (dev.apvt.sample, pid 1)", platform: Snapshot.iOSSimulator, all: all)
    }

    @Test(arguments: ["perf-mac-sample", "perf-sample"])
    func thePlantedProblemsAreFound(_ fixture: String) throws {
        let report = try Self.report(fixture)
        #expect(report.findings.map { "\($0.kind) \($0.type ?? "-")" } == ["slow-body SlowSummary", "over-invalidation ModelRow", "slow-frames SlowSummary"])
        // The app's own types only, most updates first; the row that takes a value never ran.
        #expect(report.views.first?.type == "ModelRow")
        #expect(Set(report.views.map(\.type)) == ["ModelRow", "CounterLabel", "PerfScreen", "SlowHost", "SlowSummary"])
        #expect(report.views.allSatisfy { $0.module == "app" })
        #expect(!report.hidden.isEmpty && report.hidden.allSatisfy { $0.module != "app" })
        let rows = try #require(report.views.first)
        #expect(rows.instances == 20 && rows.evaluated == 20 && rows.rows == "index 0–19")
        #expect(rows.updates >= 300 && rows.unchanged >= PerfAnalysis.mostlyUnchanged)
        // A ~30 ms body once a second; each evaluation in the window costs a frame.
        let slow = try #require(report.views.first { $0.type == "SlowSummary" })
        #expect(slow.msPerUpdate > 30 && (3...4).contains(slow.updates))
        let frames = try #require(report.frames)
        #expect(frames.slow == slow.updates && frames.slowByApvt == 0 && abs(frames.medianMs - 16.7) < 0.2)
    }

    @Test func allAddsSwiftUIsOwnTypesAfterTheAppsOwn() throws {
        let all = try Self.report("perf-mac-sample", all: true)
        #expect(all.hidden.isEmpty)
        #expect(all.views.prefix(5).allSatisfy { $0.module == "app" })
        #expect(all.views.contains { $0.type == "Button" && $0.module != "app" })
        // Findings are about the app's views either way.
        #expect(all.findings.count == 3)
    }

    @Test func textIsShortAndOneLinePerFinding() throws {
        let text = PerfFormatter.text(try Self.report("perf-mac-sample"), top: 8)
        let lines = text.split(separator: "\n")
        #expect(lines.count < 25)
        #expect(lines[0] == "perf: APVTSample (dev.apvt.sample, pid 1), 3.3s")
        #expect(lines[1].hasPrefix("frames: 190, every 16.7 ms (60 Hz), 3 slow (over 33 ms), worst 50 ms at +1.83s"))
        #expect(text.contains("  updates  inst  ms/upd  total ms  same  view"))
        #expect(text.contains("100%  ModelRow [index 0–19]"))
        #expect(text.contains("  slow-body SlowSummary: body takes 35 ms per evaluation (3×, 104 ms in all)"))
        #expect(text.contains("  over-invalidation ModelRow: all 20 instances evaluated 300× with the same result 100% of the time"))
        #expect(text.contains("  slow-frames 3 slow frames (over 33 ms, worst 50 ms) at +0.76s +1.83s +2.88s; SlowSummary's body (35 ms × 3) is the likely cause"))
        #expect(text.contains("… 9 SwiftUI types, 112 updates (--all)"))
        let topTwo = PerfFormatter.text(try Self.report("perf-mac-sample"), top: 2)
        #expect(topTwo.contains("… 3 more types (--top 5); 9 SwiftUI types"))
    }

    static func body(_ type: String, module: String? = "app", updates: Int, changes: Int, ms: Double, hint: String? = nil) -> PerfBody {
        PerfBody(type: type, modifier: false, module: module, hint: hint, updates: updates, changes: changes, ms: ms)
    }

    @Test func framesDelayedByApvtItselfAreLeftOut() {
        var response = PerfResponse(running: false)
        response.seconds = 1
        response.frames = [PerfFrame(t: 0.1, ms: 16.7), PerfFrame(t: 0.3, ms: 120), PerfFrame(t: 0.6, ms: 40), PerfFrame(t: 0.62, ms: 16.7)]
        // A snapshot from 0.2 s to 0.3 s: the 120 ms frame ending at 0.3 s is apvt's.
        response.agentWork = [PerfFrame(t: 0.3, ms: 100)]
        response.bodies = []
        let frames = PerfAnalysis.report(response, app: "A", platform: Snapshot.macOS).frames
        #expect(frames?.slow == 1 && frames?.slowByApvt == 1 && frames?.worstMs == 40)
        let text = PerfFormatter.text(PerfAnalysis.report(response, app: "A", platform: Snapshot.macOS), top: 8)
        #expect(text.contains("1 slow (over 33 ms), worst 40 ms at +0.60s; 1 more while apvt itself was reading the screen (left out)"))
        #expect(text.contains("no SwiftUI body was evaluated"))
        #expect(text.contains("slow-frames 1 slow frame (over 33 ms, worst 40 ms) at +0.60s; no SwiftUI body explains them"))
    }

    @Test func withoutTheAppsTypesEveryTypeIsShownAndGenericsAreShortened() {
        var response = PerfResponse(running: false)
        response.bodies = [Self.body("CardView<Text, EmptyView>", module: nil, updates: 40, changes: 2, ms: 1, hint: "index 2"),
                           Self.body("CardView<Image, EmptyView>", module: nil, updates: 20, changes: 1, ms: 1, hint: "index 7"),
                           Self.body("CardView<Text, EmptyView>", module: nil, updates: 10, changes: 0, ms: 0.5, hint: "index 3"),
                           Self.body("Header", module: nil, updates: 0, changes: 0, ms: 0)]
        let report = PerfAnalysis.report(response, app: "A", platform: Snapshot.iOSSimulator)
        #expect(report.hidden.isEmpty)
        #expect(report.views.map(\.type) == ["CardView"])
        #expect(report.views[0].instances == 3 && report.views[0].rows == "index 2–7")
        #expect(report.findings.map(\.kind) == ["over-invalidation"])
        #expect(report.frames == nil)
        #expect(PerfFormatter.text(report, top: 8).contains("frames: not recorded"))
    }

    @Test func fewInstancesOrChangingResultsAreNotOverInvalidation() {
        var response = PerfResponse(running: false)
        response.bodies = (0..<2).map { _ in Self.body("Pair", updates: 50, changes: 0, ms: 1) }
            + (0..<5).map { _ in Self.body("Live", updates: 50, changes: 40, ms: 1) }
            + (0..<5).map { _ in Self.body("Quiet", updates: 1, changes: 0, ms: 0.1) }
        #expect(PerfAnalysis.report(response, app: "A", platform: Snapshot.macOS).findings.isEmpty)
    }
}
