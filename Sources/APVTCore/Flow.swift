import Foundation

/// `apvt flow`: the steps that bring the app to a screen and check it, written once and run
/// again after every fix — instead of an agent typing the same launch, taps and text each time.
///
/// A flow file is YAML: a few settings and a list of steps, each an apvt command line as it
/// would be typed (without `apvt`):
///
///     app: dev.example.app          # added to every step that takes --app
///     device: iPhone 17 Pro         # optional: --device; platform: macos for a Mac app
///     steps:
///       - launch -- -screen checkout
///       - tap text:Sign in
///       - tap '#email'
///       - type ${EMAIL} --submit
///       - key tab cmd+s                # keys, as on a hardware keyboard
///       - wait 0.5
///       - assert '#total' --visible --inside screen
///       - inspect
///
/// `#` starts a comment, as in YAML: quote selectors (`'#email'`). `${NAME}` is taken from
/// `--var NAME=value` or the environment; `${NAME:-text}` falls back to text.
public struct Flow: Sendable, Equatable {
    public struct Step: Sendable, Equatable {
        /// The line in the file.
        public var line: Int
        /// As written, after `${…}`.
        public var text: String
        public var words: [String]
        public var verb: String { words.first ?? "" }
    }

    public var app: String?
    public var device: String?
    public var platform: String?
    public var name: String?
    public var steps: [Step]

    public struct ParseError: Error, CustomStringConvertible, Equatable {
        public var line: Int
        public var message: String
        public var description: String { "line \(line): \(message)" }
    }

    /// The commands a step may be. `wait <seconds>` is the flow's own.
    public static let verbs: Set<String> = ["run", "launch", "inspect", "verify", "tree", "query", "assert", "screenshot",
                                            "tap", "key", "shake", "type", "net", "logs", "crash", "status", "wait"]
    /// The ones that take --app, --device, --platform (TargetOptions).
    static let targeted: Set<String> = ["inspect", "verify", "tree", "query", "assert", "screenshot", "tap", "key", "shake", "type", "net", "logs"]

    public static func parse(_ text: String, variables: [String: String] = [:]) throws -> Flow {
        var flow = Flow(steps: [])
        var inSteps = false
        var sawSteps = false
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = stripComment(String(raw)).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "---" { continue }
            if line.hasPrefix("- ") || line == "-" {
                // A list at the top (no `steps:`) is a list of steps too.
                guard inSteps || !sawSteps else {
                    throw ParseError(line: number, message: "a step outside steps:")
                }
                inSteps = true
                var item = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                item = unquoted(item)
                let expanded = try expand(item, variables: variables, line: number)
                var words = try split(expanded, line: number)
                if words.first == "apvt" { words.removeFirst() }
                guard let verb = words.first else { throw ParseError(line: number, message: "an empty step") }
                guard verbs.contains(verb) else {
                    throw ParseError(line: number, message: "\"\(verb)\" is not a step: " + verbs.sorted().joined(separator: ", "))
                }
                if verb == "wait" {
                    guard words.count == 2, let seconds = Double(words[1]), seconds >= 0 else {
                        throw ParseError(line: number, message: "wait takes seconds: wait 0.5")
                    }
                }
                flow.steps.append(Step(line: number, text: expanded, words: words))
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { throw ParseError(line: number, message: "expected key: value or - step") }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = unquoted(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            inSteps = false
            switch key {
            case "steps":
                guard value.isEmpty else { throw ParseError(line: number, message: "steps: starts a list; write each step on its own line as - <command>") }
                inSteps = true
                sawSteps = true
            case "app": flow.app = try expand(value, variables: variables, line: number)
            case "device": flow.device = try expand(value, variables: variables, line: number)
            case "platform":
                guard ["ios-simulator", "macos"].contains(value) else { throw ParseError(line: number, message: "platform: ios-simulator or macos") }
                flow.platform = value
            case "name": flow.name = value
            default: throw ParseError(line: number, message: "unknown key \(key) (app, device, platform, name, steps)")
            }
        }
        guard !flow.steps.isEmpty else { throw ParseError(line: 1, message: "no steps") }
        return flow
    }

    /// The step's arguments, with the flow's app, device and platform where the command takes
    /// them and the step does not say otherwise.
    public func arguments(for step: Step) -> [String] {
        var words = step.words
        func has(_ flag: String) -> Bool { words.contains { $0 == flag || $0.hasPrefix(flag + "=") } }
        // Flags go before `--` (app arguments), or at the end.
        func add(_ flag: String, _ value: String?) {
            guard let value, !has(flag) else { return }
            let at = words.firstIndex(of: "--") ?? words.endIndex
            words.insert(contentsOf: [flag, value], at: at)
        }
        switch step.verb {
        case "launch":
            // `launch -- -screen x` or bare `launch`: the flow's app.
            if let app, !Self.launchHasApp(words) { words.insert(app, at: 1) }
            add("--device", device)
        case "run":
            add("--device", device)
            add("--platform", platform)
        case "crash":
            add("--app", app)
        case let verb where Self.targeted.contains(verb):
            add("--app", app)
            add("--device", device)
            add("--platform", platform)
        default:
            break
        }
        return words
    }

    /// Whether a launch step names its app: a word before `--` that is not a flag or its value.
    static func launchHasApp(_ words: [String]) -> Bool {
        let valued: Set<String> = ["--device", "--wait", "--identity"]
        var i = 1
        while i < words.count, words[i] != "--" {
            if valued.contains(words[i]) { i += 2; continue }
            if !words[i].hasPrefix("-") { return true }
            i += 1
        }
        return false
    }

    // MARK: - Text

    /// The text before a `#` that starts a comment: at the start or after a space, outside quotes.
    static func stripComment(_ line: String) -> String {
        var quote: Character?
        var previous: Character = " "
        for (offset, c) in line.enumerated() {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "#", previous == " " || previous == "\t" {
                return String(line.prefix(offset))
            }
            previous = c
        }
        return line
    }

    /// A step written as one quoted YAML scalar: `- "tap '#email'"`.
    static func unquoted(_ s: String) -> String {
        guard s.count >= 2, let first = s.first, first == "\"" || first == "'", s.last == first else { return s }
        let inner = String(s.dropFirst().dropLast())
        // `- '#email'` alone is not a command; only a quoted whole command is unwrapped.
        guard inner.contains(" "), inner.first?.isLetter == true, !inner.contains(first) || first == "\"" && !inner.contains("\"") else { return s }
        return inner
    }

    static func expand(_ s: String, variables: [String: String], line: Int) throws -> String {
        var out = ""
        var rest = Substring(s)
        while let start = rest.range(of: "${") {
            out += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].firstIndex(of: "}") else {
                throw ParseError(line: line, message: "${ without }")
            }
            var name = String(rest[start.upperBound..<end])
            var fallback: String?
            if let dash = name.range(of: ":-") {
                fallback = String(name[dash.upperBound...])
                name = String(name[..<dash.lowerBound])
            }
            guard let value = variables[name] ?? ProcessInfo.processInfo.environment[name] ?? fallback else {
                throw ParseError(line: line, message: "${\(name)} is not set: --var \(name)=… or export \(name)")
            }
            out += value
            rest = rest[rest.index(after: end)...]
        }
        return out + rest
    }

    /// Words as a shell splits them: spaces separate, quotes group, `\` escapes.
    static func split(_ s: String, line: Int) throws -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for c in s {
            if escaped { current.append(c); escaped = false; inWord = true; continue }
            if let q = quote {
                if c == q { quote = nil } else if c == "\\" && q == "\"" { escaped = true } else { current.append(c) }
                continue
            }
            switch c {
            case "\\": escaped = true
            case "'", "\"": quote = c; inWord = true
            case " ", "\t":
                if inWord { words.append(current); current = ""; inWord = false }
            default: current.append(c); inWord = true
            }
        }
        if quote != nil { throw ParseError(line: line, message: "a quote is not closed") }
        if inWord { words.append(current) }
        return words
    }
}

// MARK: - Running

public struct FlowStepResult: Sendable, Codable {
    public var line: Int
    public var step: String
    public var arguments: [String]
    /// The apvt exit code: 0 ok, 1 a check failed, 2 usage, 3 environment or app.
    public var status: Int32
    public var seconds: Double
    public var output: String
    public var summary: String
    public var passed: Bool { status == 0 }
}

public enum FlowRunner {
    /// Runs the steps `from`…`until` (1-based) with the apvt at `executable`, one process per
    /// step, in `directory` (the flow file's folder, so its relative paths are the file's). Stops at a step that exits 2 or 3 (it could not do what it says, or the app is
    /// gone), unless `keepGoing`; a failed check (1) is reported and the flow goes on.
    public static func run(_ flow: Flow, executable: String, directory: String? = nil, from: Int = 1, until: Int? = nil, keepGoing: Bool = false,
                           progress: (Int, FlowStepResult) -> Void) -> [FlowStepResult] {
        var results: [FlowStepResult] = []
        let last = min(until ?? flow.steps.count, flow.steps.count)
        guard from <= last else { return [] }
        for number in from...last {
            let step = flow.steps[number - 1]
            let arguments = flow.arguments(for: step)
            let start = Date()
            var result: FlowStepResult
            if step.verb == "wait" {
                Thread.sleep(forTimeInterval: Double(step.words[1]) ?? 0)
                result = FlowStepResult(line: step.line, step: step.text, arguments: arguments, status: 0,
                                        seconds: Date().timeIntervalSince(start), output: "", summary: "")
            } else {
                do {
                    let r = try Shell.run(executable, arguments, directory: directory, timeout: step.verb == "run" ? 3600 : 300)
                    let output = [r.stdout, r.stderr].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
                    result = FlowStepResult(line: step.line, step: step.text, arguments: arguments, status: r.status,
                                            seconds: Date().timeIntervalSince(start), output: output, summary: summary(step.verb, output))
                } catch {
                    let message = (error as? APVTError)?.message ?? "\(error)"
                    result = FlowStepResult(line: step.line, step: step.text, arguments: arguments, status: 3,
                                            seconds: Date().timeIntervalSince(start), output: message, summary: message)
                }
            }
            results.append(result)
            progress(number, result)
            if result.status >= 2 && !keepGoing { break }
        }
        return results
    }

    /// The one line that says what a step did.
    public static func summary(_ verb: String, _ output: String) -> String {
        let lines = output.split(separator: "\n").map(String.init)
        if let error = lines.first(where: { $0.hasPrefix("error:") }) {
            let why = lines.first { $0.hasPrefix("why:") }
            return error + (why.map { " · " + $0 } ?? "")
        }
        switch verb {
        case "inspect":
            // Line 1 names the app and screen; line 2 is the verdict.
            return lines.first { $0.contains("issues found") || $0.range(of: #"^\d+ errors?, \d+ warnings?"#, options: .regularExpression) != nil }
                .map { $0.hasSuffix(":") ? String($0.dropLast()) : $0 } ?? lines.first ?? ""
        case "verify":
            return lines.first { $0.hasPrefix("fixed ") } ?? lines.first ?? ""
        default:
            return lines.first ?? ""
        }
    }
}

public enum FlowFormatter {
    public static func line(_ number: Int, of total: Int, _ r: FlowStepResult) -> String {
        let mark = r.passed ? "✓" : r.status == 1 ? "✗" : "!"
        var s = "\(mark) \(number) \(r.step)"
        if r.seconds >= 0.05 { s += "  (\(String(format: "%.1f", r.seconds))s)" }
        let summary = r.summary.count > 200 ? String(r.summary.prefix(200)) + "…" : r.summary
        if !summary.isEmpty { s += "  " + summary }
        return s
    }

    /// What a step that passed warns of (a tap that most likely reached nothing), indented.
    public static func warnings(_ r: FlowStepResult) -> [String] {
        r.output.split(separator: "\n").filter { $0.hasPrefix("warning:") }.map { "    " + $0 }
    }

    /// The output of a step that failed, indented, at most `limit` lines.
    public static func details(_ r: FlowStepResult, limit: Int = 40) -> [String] {
        let lines = r.output.split(separator: "\n").map(String.init)
        var out = lines.prefix(limit).map { "    " + $0 }
        if lines.count > limit { out.append("    … \(lines.count - limit) more lines (apvt \(r.arguments.joined(separator: " ")) shows them)") }
        return out
    }

    public static func verdict(_ results: [FlowStepResult], total: Int, from: Int) -> String {
        let failed = results.filter { $0.status == 1 }.count
        if let stop = results.last, stop.status >= 2 {
            let number = from + results.count - 1
            // The steps before it brought the app to where it was: run them again too.
            return "stopped at step \(number) of \(total): it could not run (see above) · after fixing: apvt flow <file>"
        }
        if failed > 0 { return "\(results.count) steps run, \(failed) check\(failed == 1 ? "" : "s") failed (✗ above)" }
        return "all \(results.count) steps passed"
    }
}
