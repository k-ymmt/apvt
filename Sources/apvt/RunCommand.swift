import APVTCore
import APVTModel
import ArgumentParser
import Foundation

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Build the app with xcodebuild and launch it with the agent: one step after changing code.",
        discussion: """
        Finds the .xcworkspace or .xcodeproj in the current folder, its app scheme and the \
        destination (the booted simulator, or this Mac), builds, and runs apvt launch on the \
        built .app. A failed build prints only its error lines (file:line: error: …), not the log.
          apvt run                          build and launch, the scheme and platform found
          apvt run --scheme MyApp -- -screen profile
          apvt run --platform macos         when the scheme builds for both
          apvt run --no-launch              build only
        Uses Xcode's DerivedData, so builds are as incremental as in Xcode.
        """
    )

    @Option(help: ArgumentHelp("The project.", valueName: "App.xcodeproj"))
    var project: String?
    @Option(help: ArgumentHelp("The workspace.", valueName: "App.xcworkspace"))
    var workspace: String?
    @Option(help: "The scheme. Default: the only one, or the one named like the project.")
    var scheme: String?
    @Option(help: "The build configuration.")
    var configuration = "Debug"
    @Option(help: ArgumentHelp("ios-simulator or macos. Default: what the scheme builds for.", valueName: "platform"))
    var platform: String?
    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?
    @Option(help: ArgumentHelp("Give up when the agent has not answered after this many seconds.", valueName: "seconds"))
    var wait: Double = 15
    @Flag(help: "Build only.")
    var noLaunch = false
    @Flag(help: "List the build's warnings.")
    var warnings = false
    @Argument(parsing: .postTerminator, help: ArgumentHelp("Arguments for the app, after --.", valueName: "app-argument"))
    var arguments: [String] = []
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            if let platform, ![Snapshot.iOSSimulator, Snapshot.macOS].contains(platform) {
                throw APVTError(.usage, "--platform \(platform): ios-simulator or macos")
            }
            let options = BuildOptions(project: project, workspace: workspace, scheme: scheme, configuration: configuration,
                                       platform: platform, device: device, directory: FileManager.default.currentDirectoryPath)
            let report: BuildReport
            do {
                report = try XcodeBuild.build(options)
            } catch let failure as BuildFailure {
                if output.json {
                    printJSON(["error": "build failed", "scheme": failure.scheme, "errors": failure.errors, "log": failure.tail] as [String: Any])
                    return 1
                }
                print("build failed (scheme \(failure.scheme)): \(failure.errors.isEmpty ? "no error lines; the end of the log:" : "\(failure.errors.count) error\(failure.errors.count == 1 ? "" : "s")")")
                (failure.errors.prefix(30) + failure.tail).forEach { print($0) }
                if failure.errors.count > 30 { print("… \(failure.errors.count - 30) more") }
                return 1
            }
            var text = "built \(report.scheme) (\(report.configuration)) for \(report.destination) in \(String(format: "%.1f", report.seconds))s"
            if !report.warnings.isEmpty { text += ", \(report.warnings.count) warning\(report.warnings.count == 1 ? "" : "s")" + (warnings ? ":" : " (--warnings lists them)") }
            if !output.json {
                print(text)
                if warnings { report.warnings.forEach { print($0) } }
            }
            if noLaunch {
                if output.json { printJSON(report) } else { print("app: \(report.app)") }
                return 0
            }
            let launch = try Session.launch(LaunchOptions(app: report.app, device: report.deviceUDID, arguments: arguments, wait: wait),
                                            platform: report.platform)
            if output.json {
                printJSON(RunReport(build: report, launch: launch))
                return 0
            }
            print("launched \(launch.agent.title) · \(launch.agent.place); its agent answers")
            print("next: apvt inspect   # then fix, apvt run again, apvt verify --baseline <saved.json>")
            return 0
        }
    }
}

struct RunReport: Encodable {
    var build: BuildReport
    var launch: LaunchReport
}

struct Tap: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Tap (macOS: click) a node: a button, a row, a link, a text field — then wait for the screen to settle.",
        discussion: """
        Selectors as in apvt query: @12, #reload, text:Settings, type:Button,text:Save. The \
        middle of the node's visible part is tapped. iOS: a synthesized touch, as a finger's \
        (SwiftUI buttons and gestures, UIKit controls, list rows); macOS: a mouse click posted \
        to the app's own event queue. No Accessibility permission, no simulator window needed. \
        A toggle, a switch or a row holding one is tapped on its switch, and the tap says \
        whether it flipped ("switch @30 Switch: off → on"). --modifiers holds keys during the \
        tap (⌘-click to add to a selection, ⇧-click to extend it); on iOS they are held on \
        the simulated hardware keyboard, so UIEvent and gesture modifierFlags see them. \
        --double taps twice; --right right-clicks (macOS: context menus).
          apvt tap '#reload' && apvt net --after 2
          apvt tap text:Settings && apvt inspect
          apvt tap text:Row 3 --modifiers cmd      # ⌘-click: add row 3 to the selection
          apvt tap '#photo' --right && apvt tree   # macOS context menu
        """
    )

    @Argument(help: "What to tap: @12, #identifier, text:Sub, type:Button,text:Save.")
    var selector: String
    @Option(help: ArgumentHelp("When the selector matches several nodes: the n-th (from 1).", valueName: "n"))
    var index: Int?
    @Flag(help: "Do not synthesize a touch or click: a control's actions, a row's selection, or accessibility activation.")
    var fallback = false
    @Option(help: ArgumentHelp("Modifier keys held during the tap: cmd, shift, option, ctrl (comma-separated; command/⌘, alt/opt, control).", valueName: "keys"))
    var modifiers: String?
    @Flag(help: "Tap (click) twice: a double click.")
    var double = false
    @Flag(help: "macOS: click with the right button (a context menu).")
    var right = false
    @Flag(help: "Also match system chrome and private views (a #identifier reaches them on its own when nothing of the app's matches).")
    var includeSystem = false
    @OptionGroup var target: TargetOptions
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            var style = Session.TapStyle(clicks: double ? 2 : 1, right: right)
            if let modifiers {
                do { style.modifiers = try KeyCombo.parseModifiers(modifiers) } catch {
                    throw APVTError(.usage, "--modifiers \(modifiers): \(error)", fix: ["apvt tap \(selector) --modifiers cmd,shift"])
                }
            }
            if double && right { throw APVTError(.usage, "--double and --right together: a right double click is not supported") }
            let report = try Session.tap(target.target, selector: try NodeSelector(selector), index: index, fallback: fallback, style: style,
                                         includeSystem: includeSystem)
            if output.json { printJSON(report); return 0 }
            let article = "aeiou".contains(report.method.first ?? "x") ? "an" : "a"
            var how = report.method == "focus" ? "by giving it the keyboard focus" : "with \(article) \(report.method)"
            if let held = report.modifiers { how += " holding \(held)" }
            var line = "tapped \(report.node) at (\(Describe.number(report.x)),\(Describe.number(report.y))) \(how)"
            if let hit = report.hit { line += " (under it: \(hit))" }
            print(line)
            if let before = report.switchBefore, let after = report.switchAfter {
                let name = report.switchNode ?? report.node
                if before != after {
                    print("switch \(name): \(before ? "on" : "off") → \(after ? "on" : "off")")
                } else {
                    print("warning: switch \(name) is still \(after ? "on" : "off") after the tap (disabled, or the app sets it back) · apvt tap \(selector) --fallback")
                }
            } else if report.switchNode != nil || report.switchBefore != nil {
                print("note: the tap aimed at switch \(report.switchNode ?? report.node), but the agent could not read whether it is on · apvt screenshot shows it")
            }
            if let menu = report.menu { print(menu) }
            if let note = report.note { print("note: \(note)") }
            if let warning = report.warning { print("warning: \(warning)") }
            if report.covered, let hit = report.hit {
                print("warning: the tap landed on \(hit), which covers the node there: it got the tap · apvt inspect shows the overlap")
            }
            if let after = report.settledAfter {
                print("the screen settled \(String(format: "%.1f", after))s later · next: apvt inspect · apvt net --after <id> · apvt logs --since 10s")
            } else {
                print("the screen had not settled 5s later (loading, or animating) · next: apvt inspect --settle")
            }
            return 0
        }
    }
}

struct Key: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Press keys in the app, as on a hardware keyboard: shortcuts, Tab, Esc, arrows, Return, Delete.",
        discussion: """
        Each argument is one key, with the modifiers held for it: cmd+s, shift+tab, esc, up, \
        return, delete, cmd+shift+z, ctrl+a, f5, space, a, ?. Keys are those of a US \
        keyboard (Z is shift+z, ? is shift+/). Prints one line per key: where it went (a menu \
        item, a key command, the focused view) and what has focus after it; then waits for the \
        screen to settle, as apvt tap does. To enter text, apvt type is faster.
        macOS: key events posted to the app's own queue, so menu key equivalents, SwiftUI \
        .keyboardShortcut and .onKeyPress, keyDown and the field editor react as to real keys. \
        iOS: hardware-keyboard events through UIKit (key commands, .keyboardShortcut, \
        .onKeyPress, pressesBegan, focus, text editing); --direct runs the matching key command \
        or text edit without an event.
          apvt key cmd+s && apvt inspect
          apvt tap '#name' && apvt key tab tab     # move focus two fields on
          apvt key down down return                # pick the third item of a list
          apvt key esc                             # close a sheet or popover
        """
    )

    @Argument(help: ArgumentHelp("Keys, pressed in order: cmd+s, shift+tab, esc, up, return.", valueName: "key"))
    var keys: [String]
    @Flag(help: "iOS: run the key command (or text edit) the key means directly, without a keyboard event.")
    var direct = false
    @OptionGroup var target: TargetOptions
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            var combos: [KeyCombo] = []
            for key in keys {
                do { combos.append(try KeyCombo.parse(key)) } catch {
                    throw APVTError(.usage, "\(error)", fix: ["apvt key cmd+s   # a modifier, +, a key", "apvt key --help   # the key names"])
                }
            }
            let report = try Session.key(target.target, keys: combos, direct: direct)
            if output.json { printJSON(report); return 0 }
            for key in report.keys {
                var line = "pressed \(key.symbol) (\(key.key)) → \(key.receiver ?? "?") with \(key.method == "key command" ? "the" : "a") \(key.method)"
                if let after = key.focusedAfter, after != key.focusedBefore {
                    line += " · focus now: \(after)"
                } else if key.focusedAfter == nil, key.focusedBefore != nil {
                    line += " · focus now: none"
                }
                if let value = key.value { line += " · value: \"\(value)\"" }
                print(line)
            }
            if let after = report.settledAfter {
                print("the screen settled \(String(format: "%.1f", after))s later · next: apvt inspect · apvt tree")
            } else {
                print("the screen had not settled 5s later (loading, or animating) · next: apvt inspect --settle")
            }
            return 0
        }
    }
}

struct Shake: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Shake the simulator (Device › Shake) and say which of the app's motion handlers got it.",
        discussion: """
        iOS Simulator only. Sends what Simulator's Device › Shake sends (simctl notify_post \
        com.apple.UIKit.SimulatorShake); UIKit gives the shake to the key window's first \
        responder, and it goes up the responder chain until a motionBegan / motionEnded \
        override keeps it. Prints where it was sent, which of the app's overrides got it \
        (watched, not changed), then waits for the screen to settle, as apvt tap does. \
        --direct sends the shake from inside the app instead (the motion event given to the \
        first responder), for when the simulator's shake does not reach it.
        Not reached: shake detection from CoreMotion's accelerometer (the simulator has none).
          apvt shake && apvt inspect
          apvt tap '#editor' && apvt shake       # shake to undo, with the field focused
        """
    )

    @Flag(help: "Send the shake inside the app (the agent calls the first responder's motionBegan / motionEnded) instead of through the simulator.")
    var direct = false
    @OptionGroup var target: TargetOptions
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let report = try Session.shake(target.target, direct: direct)
            if output.json { printJSON(report); return 0 }
            for line in ShakeText.lines(report) { print(line) }
            return 0
        }
    }
}

struct Crash: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Why the app crashed: the cause, the line it crashed on, what it printed and requested just before.",
        discussion: """
        Reads what the agent recorded until the crash (stdout/stderr, requests, hangs, the \
        signal or exception and its frames) and the system's crash report, symbolicated with \
        file:line when the build has debug info. Works after the app is gone.
          apvt tap '#save' || apvt crash
          apvt crash --app dev.example.app
        """
    )

    @Option(help: ArgumentHelp("The app: bundle id, name or pid. Default: the last app that crashed.", valueName: "app"))
    var app: String?
    @Option(help: ArgumentHelp("Lines from just before the crash.", valueName: "N"))
    var lines = 8
    @Option(help: ArgumentHelp("Wait up to this long for the system's crash report.", valueName: "seconds"))
    var wait: Double = 8
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let runs = Flight.all().filter { flight in app.map(flight.matches) ?? true }
            guard let flight = runs.first(where: \.crashed) else {
                var why = "no app with the agent has crashed since the agent recorded it (the flight files keep a day)"
                if let last = runs.first {
                    why = "the last run of \(last.app) (pid \(last.pid)) " + (last.running ? "is still running" : last.exited ? "exited without crashing" : "ended without crashing (killed, or relaunched)")
                }
                throw APVTError(.usage, "no crash recorded\(app.map { " for \($0)" } ?? "")", why: why,
                                fix: ["apvt logs --level error   # if it is still running", "apvt launch <app>   # crashes are recorded for apps started with the agent"])
            }
            var report = CrashReport.find(pid: flight.pid, since: flight.start, appImage: flight.executable)
            // The system writes its report a few seconds after the crash.
            let deadline = Date().addingTimeInterval(min(wait, max(0, 20 - Date().timeIntervalSince(flight.modified))))
            while report == nil, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.5)
                report = CrashReport.find(pid: flight.pid, since: flight.start, appImage: flight.executable)
            }
            if output.json {
                printJSON(CrashJSON(app: flight.app, pid: flight.pid, crashedAt: flight.modified, cause: flight.cause,
                                    exception: flight.exception, signal: flight.signal?.name, runtimeMessage: flight.runtimeMessage,
                                    report: report, before: Array(flight.events.suffix(lines)), frames: flight.exceptionStack.isEmpty ? flight.frames : flight.exceptionStack))
                return 0
            }
            if let newer = runs.first, newer.pid != flight.pid {
                print("note: \(newer.app) ran again since (pid \(newer.pid)\(newer.running ? ", running" : "")); this is the last crash")
            }
            print(CrashFormatter.text(flight, report: report, lines: lines))
            return 0
        }
    }
}

struct CrashJSON: Encodable {
    var app: String
    var pid: Int32
    var crashedAt: Date
    var cause: String
    var exception: String?
    var signal: String?
    var runtimeMessage: String?
    var report: CrashReport?
    var before: [Flight.Event]
    var frames: [String]
}
