@testable import APVTCore
import Foundation
import Testing

@Suite("apvt flow: the file, the arguments each step gets, what is printed")
struct FlowTests {
    static let file = """
    # Sign in and check the total.
    name: checkout
    app: dev.example.app
    device: "iPhone 17 Pro"   # quoted values lose their quotes
    steps:
      - launch -- -screen checkout
      - tap '#email'            # a quoted selector: # starts a comment otherwise
      - type "${EMAIL}" --submit
      - "tap text:Continue"
      - wait 0.5
      - apvt assert '#total' --visible --inside screen
      - inspect --app other.app
      - run --scheme App
      - crash
    """

    @Test func stepsAreCommandLines() throws {
        let flow = try Flow.parse(Self.file, variables: ["EMAIL": "a b@x.dev"])
        #expect(flow.name == "checkout" && flow.app == "dev.example.app" && flow.device == "iPhone 17 Pro")
        #expect(flow.steps.map(\.verb) == ["launch", "tap", "type", "tap", "wait", "assert", "inspect", "run", "crash"])
        #expect(flow.steps[1].words == ["tap", "#email"])
        #expect(flow.steps[2].words == ["type", "a b@x.dev", "--submit"])
        #expect(flow.steps[3].words == ["tap", "text:Continue"])
        #expect(flow.steps[5].words.first == "assert")
        #expect(flow.steps[0].line == 6)
    }

    @Test func theFlowsAppAndDeviceGoWhereTheCommandTakesThem() throws {
        let flow = try Flow.parse(Self.file, variables: ["EMAIL": "e"])
        let args = flow.steps.map { flow.arguments(for: $0) }
        #expect(args[0] == ["launch", "dev.example.app", "--device", "iPhone 17 Pro", "--", "-screen", "checkout"])
        #expect(args[1] == ["tap", "#email", "--app", "dev.example.app", "--device", "iPhone 17 Pro"])
        // The step's own --app wins.
        #expect(args[6] == ["inspect", "--app", "other.app", "--device", "iPhone 17 Pro"])
        #expect(args[7] == ["run", "--scheme", "App", "--device", "iPhone 17 Pro"])
        #expect(args[8] == ["crash", "--app", "dev.example.app"])
        // A launch that names its app keeps it.
        let named = try Flow.parse("app: a\nsteps:\n  - launch --wait 5 B.app -- -x\n")
        #expect(named.arguments(for: named.steps[0]) == ["launch", "--wait", "5", "B.app", "--", "-x"])
        #expect(Flow.launchHasApp(["launch", "--device", "X", "--rebuild"]) == false)
    }

    @Test func variablesComeFromVarTheEnvironmentOrADefault() throws {
        let flow = try Flow.parse("steps:\n  - type ${A:-fallback} ${HOME}\n", variables: [:])
        #expect(flow.steps[0].words == ["type", "fallback", ProcessInfo.processInfo.environment["HOME"]!])
        #expect(throws: Flow.ParseError(line: 2, message: "${NOPE_NOT_SET} is not set: --var NOPE_NOT_SET=… or export NOPE_NOT_SET")) {
            try Flow.parse("steps:\n  - type ${NOPE_NOT_SET}\n")
        }
    }

    @Test func mistakesNameTheirLine() {
        #expect(throws: Flow.ParseError.self) { try Flow.parse("app: a\n") }
        do {
            _ = try Flow.parse("app: a\nsteps:\n  - tapp '#x'\n")
            Issue.record("parsed")
        } catch let error as Flow.ParseError {
            #expect(error.line == 3 && error.message.hasPrefix("\"tapp\" is not a step"))
        } catch {}
        #expect(throws: Flow.ParseError.self) { try Flow.parse("steps:\n  - wait soon\n") }
        #expect(throws: Flow.ParseError.self) { try Flow.parse("steps:\n  - tap 'open\n") }
        #expect(throws: Flow.ParseError.self) { try Flow.parse("colour: red\nsteps:\n  - inspect\n") }
        // A bare list is a flow too.
        #expect((try? Flow.parse("- inspect\n- tree\n"))?.steps.count == 2)
    }

    @Test func eachStepIsOneLine() {
        let inspect = "APVTSample (dev.apvt.sample) · form\n1 error, 1 warning:\n@25 Button #submit …"
        #expect(FlowRunner.summary("inspect", inspect) == "1 error, 1 warning")
        #expect(FlowRunner.summary("inspect", "x · y\nno issues found (210 nodes checked)") == "no issues found (210 nodes checked)")
        #expect(FlowRunner.summary("tap", "error: no node matches #x\nwhy: gone\nfix: apvt tree") == "error: no node matches #x · why: gone")
        #expect(FlowRunner.summary("tap", "tapped @3 Button\nthe screen settled") == "tapped @3 Button")

        let ok = FlowStepResult(line: 5, step: "tap '#a'", arguments: [], status: 0, seconds: 1.24, output: "tapped", summary: "tapped")
        #expect(FlowFormatter.warnings(ok).isEmpty)
        let missed = FlowStepResult(line: 5, step: "tap '#a'", arguments: [], status: 0, seconds: 1, output: "tapped\nwarning: not reached\nsettled", summary: "tapped")
        #expect(FlowFormatter.warnings(missed) == ["    warning: not reached"])
        let failed = FlowStepResult(line: 6, step: "inspect", arguments: [], status: 1, seconds: 0.6, output: "1 error", summary: "1 error")
        let stopped = FlowStepResult(line: 7, step: "tap '#b'", arguments: ["tap", "#b"], status: 3, seconds: 0, output: "error: x", summary: "error: x")
        #expect(FlowFormatter.line(1, of: 3, ok) == "✓ 1 tap '#a'  (1.2s)  tapped")
        #expect(FlowFormatter.line(2, of: 3, failed).hasPrefix("✗ 2 inspect"))
        #expect(FlowFormatter.line(3, of: 3, stopped) == "! 3 tap '#b'  error: x")
        #expect(FlowFormatter.verdict([ok], total: 1, from: 1) == "all 1 steps passed")
        #expect(FlowFormatter.verdict([ok, failed], total: 2, from: 1) == "2 steps run, 1 check failed (✗ above)")
        #expect(FlowFormatter.verdict([ok, failed, stopped], total: 4, from: 2).hasPrefix("stopped at step 4 of 4"))
    }

    @Test func theExampleFlowsParse() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for sample in ["APVTSample", "APVTMacSample"] {
            let folder = root.appendingPathComponent("Examples/\(sample)/flows")
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".yml") }
            #expect(!files.isEmpty)
            for name in files {
                let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                #expect(throws: Never.self) { try Flow.parse(text) }
            }
        }
    }
}
