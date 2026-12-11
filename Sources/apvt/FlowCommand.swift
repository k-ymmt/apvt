import APVTCore
import ArgumentParser
import Foundation

struct FlowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "flow",
        abstract: "Run the steps in a flow file (launch, tap, type, check) and say which passed: one command to bring a screen back and check it after each fix.",
        discussion: """
        A flow file is YAML: app, device or platform, and steps, each an apvt command as typed \
        without "apvt". The flow's app, device and platform are added to each step that takes \
        them. Steps run in the file's folder. `wait <seconds>` pauses. Quote selectors: `#` starts a YAML comment.
          app: dev.example.app
          steps:
            - launch -- -screen checkout
            - tap '#email'
            - type ${EMAIL} --submit
            - assert '#total' --visible --inside screen
            - inspect
        A failed check (inspect finds issues, assert or verify fails) is marked ✗ and the flow \
        goes on; a step that cannot run (no app, a selector that matches nothing, a crash) \
        stops it and prints that step's output.
        Exit 0: every step passed. 1: a check failed. 3: stopped at a step.
          apvt flow flows/checkout.yml
          apvt flow flows/checkout.yml --from 3 --verbose
          apvt flow flows/checkout.yml --var EMAIL=a@b.dev --device 'iPhone 17'
        """
    )

    @Argument(help: ArgumentHelp("The flow file (.yml).", valueName: "file"))
    var file: String
    @Option(help: ArgumentHelp("Start at this step (1-based); the earlier steps are skipped.", valueName: "N"))
    var from = 1
    @Option(help: ArgumentHelp("Stop after this step.", valueName: "N"))
    var until: Int?
    @Option(name: .customLong("var"), help: ArgumentHelp("A value for ${NAME} in the file (the environment is used too).", valueName: "NAME=value"))
    var variables: [String] = []
    @Option(help: ArgumentHelp("Use this app instead of the file's.", valueName: "app"))
    var app: String?
    @Option(help: ArgumentHelp("Use this simulator instead of the file's.", valueName: "name|udid"))
    var device: String?
    @Option(help: ArgumentHelp("ios-simulator or macos, instead of the file's.", valueName: "platform"))
    var platform: String?
    @Flag(help: "Go on after a step that could not run.")
    var keepGoing = false
    @Flag(help: "Print every step's whole output.")
    var verbose = false
    @Flag(help: "Print the steps as JSON (each with its arguments, exit code and output).")
    var json = false

    func run() throws {
        try apvt.run(json: json) {
            guard let data = FileManager.default.contents(atPath: file), let text = String(data: data, encoding: .utf8) else {
                throw APVTError(.io, "cannot read \(file)", fix: ["ls \((file as NSString).deletingLastPathComponent.isEmpty ? "." : (file as NSString).deletingLastPathComponent)"])
            }
            var values: [String: String] = [:]
            for v in variables {
                guard let eq = v.firstIndex(of: "=") else { throw APVTError(.usage, "--var \(v): expected NAME=value") }
                values[String(v[..<eq])] = String(v[v.index(after: eq)...])
            }
            var flow: Flow
            do {
                flow = try Flow.parse(text, variables: values)
            } catch let error as Flow.ParseError {
                throw APVTError(.usage, "\(file): \(error)", why: "a flow is app:, device: or platform:, then steps: with one apvt command per - line",
                                fix: ["apvt flow --help"])
            }
            if let app { flow.app = app }
            if let device { flow.device = device }
            if let platform { flow.platform = platform }
            let total = flow.steps.count
            guard from >= 1, from <= total, (until ?? total) >= from else {
                throw APVTError(.usage, "--from \(from)\(until.map { " --until \($0)" } ?? ""): the flow has steps 1…\(total)")
            }
            // Steps run in the file's folder: a baseline or project next to the flow is found
            // wherever the flow is started from.
            let directory = URL(fileURLWithPath: file).deletingLastPathComponent().path
            guard let executable = Bundle.main.executablePath else { throw APVTError(.environment, "cannot find the apvt executable") }

            if !json {
                var header = "flow \(flow.name ?? file): \(total) step\(total == 1 ? "" : "s")"
                if let app = flow.app { header += " on \(app)" }
                if let device = flow.device { header += " (\(device))" }
                if from > 1 || until != nil { header += ", running \(from)…\(min(until ?? total, total))" }
                print(header)
            }
            setvbuf(stdout, nil, _IOLBF, 0)
            let results = FlowRunner.run(flow, executable: executable, directory: directory, from: from, until: until, keepGoing: keepGoing) { number, result in
                guard !json else { return }
                print(FlowFormatter.line(number, of: total, result))
                if verbose {
                    for line in result.output.split(separator: "\n", omittingEmptySubsequences: false) { print("    " + line) }
                } else if !result.passed {
                    FlowFormatter.details(result).forEach { print($0) }
                } else {
                    FlowFormatter.warnings(result).forEach { print($0) }
                }
            }
            let stopped = results.last.map { $0.status >= 2 } ?? false
            let failed = results.contains { $0.status == 1 }
            let code: Int32 = results.contains { $0.status >= 2 } ? 3 : failed ? 1 : 0
            if json {
                printJSON(FlowJSON(file: file, app: flow.app, device: flow.device, platform: flow.platform, from: from,
                                   steps: results, passed: code == 0, stoppedAt: stopped ? from + results.count - 1 : nil))
            } else {
                print(FlowFormatter.verdict(results, total: total, from: from).replacingOccurrences(of: "<file>", with: file))
            }
            return code
        }
    }
}

struct FlowJSON: Encodable {
    var file: String
    var app: String?
    var device: String?
    var platform: String?
    var from: Int
    var steps: [FlowStepResult]
    var passed: Bool
    var stoppedAt: Int?
}
