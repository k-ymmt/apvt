import APVTCore
import APVTModel
import ArgumentParser
import Foundation

// MARK: - perf

struct Perf: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "perf",
        abstract: "Which SwiftUI views re-evaluate their body, how often and how slowly, and the frames that came late.",
        discussion: """
        Measures a window of the running app: SwiftUI body evaluations per view type (from \
        SwiftUI's AttributeGraph profiler, a private API) and the interval before each frame.
          apvt perf                         the next 3 seconds (--for 10)
          apvt perf -- apvt tap '#refresh'  while a command runs, and 0.5 s after (--for)
          apvt perf start · … · apvt perf stop     around anything (a flow, your own taps)
          apvt perf report f.json           again, from a measurement saved with --save
        Prints frames (slow: over 33 ms), the view types with the most body evaluations \
        (updates, instances, ms per update, total ms, share with the same result) and findings: \
        slow-body, over-invalidation (many instances re-evaluated for nothing), slow-frames. \
        Counts are hints: "same" is exact on macOS and approximate in the simulator.
        """,
        subcommands: [Measure.self, Start.self, Stop.self, Report.self],
        defaultSubcommand: Measure.self
    )

    struct ReportOptions: ParsableArguments {
        @Option(help: ArgumentHelp("Rows of view types to print.", valueName: "N"))
        var top = 8
        @Flag(help: "Also list SwiftUI's own view types and modifiers.")
        var all = false
        @Option(help: ArgumentHelp("Write the agent's measurement (no app data: type names and counts) to a JSON file.", valueName: "file.json"))
        var save: String?
    }

    struct Measure: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "measure", abstract: "Measure for a while, or while a command runs (the default).")
        @Option(name: .customLong("for"), help: ArgumentHelp("Seconds to measure; with a command, seconds after it ends (default 3, with a command 0.5).", valueName: "seconds"))
        var duration: Double?
        @OptionGroup var report: ReportOptions
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag
        @Argument(parsing: .postTerminator, help: ArgumentHelp("After --: a command to run while measuring (apvt … runs this apvt).", valueName: "command"))
        var command: [String] = []

        func run() throws {
            try apvt.run(json: output.json) {
                let (_, agent) = try Session.perf(target.target, PerfCommand(action: "start"))
                var status: Int32 = 0
                do {
                    if command.isEmpty {
                        Thread.sleep(forTimeInterval: duration ?? 3)
                    } else {
                        status = try runCommand(command)
                        Thread.sleep(forTimeInterval: duration ?? 0.5)
                    }
                } catch {
                    _ = try? Session.perf(target.target, PerfCommand(action: "stop"))
                    throw error
                }
                var t = target.target
                t.app = t.app ?? "\(agent.pid)"
                let (response, _) = try Session.perf(t, PerfCommand(action: "stop"))
                try printReport(response, agent: agent, options: report, json: output.json)
                if status != 0 {
                    FileHandle.standardError.write(Data("note: \(command.joined(separator: " ")) exited \(status)\n".utf8))
                }
                return status
            }
        }

        /// Runs the command with its output passed through; `apvt` is this executable.
        private func runCommand(_ command: [String]) throws -> Int32 {
            let process = Process()
            var arguments = command
            if arguments[0] == "apvt", let me = Bundle.main.executablePath {
                process.executableURL = URL(fileURLWithPath: me)
                arguments.removeFirst()
            } else if arguments[0].contains("/") {
                process.executableURL = URL(fileURLWithPath: arguments.removeFirst())
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            }
            process.arguments = arguments
            do { try process.run() } catch {
                throw APVTError(.usage, "could not run \(command.joined(separator: " "))", why: error.localizedDescription)
            }
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "start", abstract: "Open a perf window (one that is open is thrown away); apvt perf stop prints it.")
        @OptionGroup var target: TargetOptions

        func run() throws {
            try apvt.run(json: false) {
                let (_, agent) = try Session.perf(target.target, PerfCommand(action: "start"))
                print("\(agent.title): measuring; use the app, then: apvt perf stop")
                return 0
            }
        }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "stop", abstract: "Close the perf window and print what was measured.")
        @OptionGroup var report: ReportOptions
        @OptionGroup var target: TargetOptions
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let (response, agent) = try Session.perf(target.target, PerfCommand(action: "stop"))
                try printReport(response, agent: agent, options: report, json: output.json)
                return 0
            }
        }
    }
}

extension Perf {
    struct Report: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "report", abstract: "Print a measurement saved with --save again.")
        @Argument(help: ArgumentHelp("The file apvt perf --save wrote.", valueName: "file.json"))
        var file: String
        @Option(help: ArgumentHelp("Rows of view types to print.", valueName: "N"))
        var top = 8
        @Flag(help: "Also list SwiftUI's own view types and modifiers.")
        var all = false
        @OptionGroup var output: JSONFlag

        func run() throws {
            try apvt.run(json: output.json) {
                let response: PerfResponse
                do {
                    response = try AgentWire.runtimeDecoder().decode(PerfResponse.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
                } catch {
                    throw APVTError(.io, "could not read \(file) as a measurement", why: "\(error)", fix: ["apvt perf --save \(file)   # writes one"])
                }
                let report = PerfAnalysis.report(response, app: file, platform: "", all: all)
                if output.json { printJSON(report); return 0 }
                print(PerfFormatter.text(report, top: top))
                return 0
            }
        }
    }
}

private func printReport(_ response: PerfResponse, agent: RunningAgent, options: Perf.ReportOptions, json: Bool) throws {
    if let save = options.save {
        let encoder = AgentWire.runtimeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(response).write(to: URL(fileURLWithPath: save)) } catch {
            throw APVTError(.io, "could not write \(save)", why: error.localizedDescription)
        }
    }
    let report = PerfAnalysis.report(response, app: agent.title, platform: agent.platform, all: options.all)
    if json { printJSON(report); return }
    print(PerfFormatter.text(report, top: options.top))
}
