import APVTCore
import APVTModel
import ArgumentParser
import Foundation

@main
struct APVT: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apvt",
        abstract: "See what your views really look like: layout issues, the view tree and frames of a running iOS Simulator or macOS app.",
        discussion: """
        QUICK START
          apvt run [-- args]      build the Xcode project here and launch it
          apvt launch <App.app|bundle-id> [-- args]  or launch a built app
          apvt tap '#id'          tap / click a node, then wait for the screen
          apvt key cmd+s tab      press keys as on a hardware keyboard
          apvt shake              iOS Simulator: Device › Shake, and who got it
          apvt inspect --source . --save before.json issues: @N nodes, frames,
                                                     fixes, likely source lines
          … fix the code, apvt run again …
          apvt verify --baseline before.json --source .
                                                     fixed / still there / new
          apvt query @N           one node: ancestors, text metrics, issues
          apvt screenshot f.png   issues outlined, when you need to look
          apvt net / apvt logs    the app's HTTP requests and its log lines;
                                  apvt net mock|fail|rewrite <url> changes them
          apvt crash              why the app crashed: cause, file:line, what
                                  came just before
          apvt perf [-- cmd]      SwiftUI bodies evaluated too often or too
                                  slowly, and late frames
          apvt flow f.yml         run the launch / tap / type / check steps in a
                                  file again after each fix: ✓ / ✗ per step

        inspect already says how to fix what it finds; `apvt rules` is the full \
        list, not a step. Frames are points (x,y wxh) from the top-left of the \
        screen (macOS: the window). Exit codes: 0 ok, 1 error found, 2 usage, \
        3 environment or app.
        More: apvt guide (workflow, selectors, Xcode launches) · apvt skill \
        (SKILL.md for coding agents) · apvt <command> --help
        """,
        version: "0.9.0",
        subcommands: [Run.self, FlowCommand.self, Launch.self, Setup.self, Teardown.self, Status.self, LaunchEnv.self, Inspect.self, Verify.self, Tree.self, Query.self, Assert.self,
                      Screenshot.self, Tap.self, Key.self, Shake.self, TypeText.self, Net.self, Logs.self, Perf.self, Crash.self, Rules.self, Guide.self, Skill.self, Debug.self]
    )
}

// MARK: - guide / skill

struct Guide: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "The full workflow: launching, selectors, frames, Xcode launches, exit codes.")

    static let text = """
        apvt reads the live UI of an app in the iOS Simulator or of a macOS app — UIKit, AppKit \
        and SwiftUI views alike, with frames in points — and reports layout mistakes: content \
        past the screen's or window's edge, truncated or squeezed text, overlaps, clipping, the \
        unsafe area, tiny tap targets, ambiguous and broken Auto Layout constraints. The app \
        needs no code changes: a small agent library is loaded into it at launch.

        WORKFLOW
          1. apvt run [-- args]    builds the .xcodeproj / .xcworkspace here (the app
                                   scheme, for the booted simulator or this Mac) and
                                   launches it; a failed build prints only its errors
             apvt launch <app>     or starts a built app with the agent: a macOS .app,
                                   a simulator .app, or the bundle id of an app
                                   installed on the booted simulator
                                   (from Xcode or Xcode MCP: pass the variables of
                                   `apvt launch-env` to that launch instead)
          2. go to the screen      apvt tap '#id' / apvt tap text:Settings taps (iOS) or
                                   clicks (macOS) a node and waits until the screen
                                   settles; apvt type "text" fills the focused field;
                                   apvt key cmd+s tab esc presses keys (shortcuts,
                                   Tab, arrows); tap --modifiers cmd / --double /
                                   --right (macOS) for ⌘-click, double, context menu;
                                   apvt shake (iOS) shakes the simulator
          3. apvt inspect          issues on the current screen / in the key window,
                                   with @N
          4. apvt query @N         one node: ancestors, text metrics, issues
             apvt tree             the view tree with frames
             apvt assert <sel> …   check what you meant (--inside screen, …)
             apvt screenshot f.png issues outlined and labelled @N
          5. fix, rebuild, apvt launch again, apvt inspect again

        FLOWS (the steps to a screen, written once)
          apvt flow checkout.yml   runs the steps in the file, one apvt command per
                                   line, and prints ✓ / ✗ and one line per step
            app: dev.example.app   added as --app (launch: the app) to each step
            device: iPhone 17 Pro  or platform: macos
            steps:
              - launch -- -screen checkout     (or: run -- -screen checkout)
              - tap '#email'                   quote selectors: # is a comment
              - type "${EMAIL:-a@b.dev}" --submit
              - key tab cmd+s
              - wait 0.5
              - assert '#total' --visible --inside screen
              - inspect
          A failed check (inspect error, assert, verify) is ✗ and the flow goes on;
          a step that cannot run (no match, a crash) stops it with its output.
          Steps run in the file's folder. --from N / --until N, --var NAME=value,
          --verbose. Exit 0 all passed, 1 a check failed, 3 stopped.

        NETWORK AND LOGS (the agent records from launch)
          apvt net                 the app's HTTP requests: #id method status time url
          apvt net show <id>       headers and bodies (JSON pretty-printed)
          apvt net mock <url> --json '…' [--status 500] [--delay ms] [--times n]
          apvt net fail <url> --error offline|timeout|dns|…
          apvt net rewrite <url> --set 'items[0].title="Long"' [--status …]
                                   long texts, empty lists, errors without a
                                   backend; rules last until apvt net remove
          apvt net save f.har      the requests and responses as a HAR file
          apvt net replay f.har [--strict]
                                   answer from the file (a saved run, or a HAR
                                   exported from Proxyman, Charles, a browser);
                                   --strict fails everything else
          apvt logs [--level error] [--since 30s]
                                   os_log / Logger / NSLog and print / stderr
          apvt logs --level hang   main-thread hangs of a second or more, with
                                   the app's function that blocked it
          inspect says when requests failed, rules are active, errors were
          logged or the main thread hung. --settle waits for loading to end.

        CRASHES
          apvt crash               the last crash: the cause (Swift's message, the
                                   exception), the app's frame with file:line, the
                                   crashed thread, and the prints, requests and hangs
                                   just before. After tap or type, a crash is said at
                                   once; a command that finds the app gone says so.

        PERFORMANCE (SwiftUI)
          apvt perf                the next 3 s (--for N): frames (slow: over 33 ms),
                                   the app's view types by body evaluations
                                   (updates, instances, ms per update, share with
                                   the same result) and findings: slow-body,
                                   over-invalidation, slow-frames, each with a fix
          apvt perf -- apvt tap '#refresh'
                                   while a command runs (a tap, a flow), +0.5 s
          apvt perf start · apvt perf stop
                                   around anything
          --top N, --all (SwiftUI's own types too), --json, --save f.json
          (apvt perf report f.json prints it again).
          Reads SwiftUI's AttributeGraph profiler (private API); "same" is exact
          on macOS, approximate in the simulator: findings are hints.

        SELECTORS (query, assert, tree --root)
          @12   #identifier   text:Sub   text="Exact text"   type:Button
          role:control   type:Text,text:Inbox (terms joined by commas)

        Frames are points (x,y widthxheight), origin top-left: of the screen on iOS,
        of the window (title bar included) on macOS, where one window is looked at —
        the key window, or --window <number|title>.
        Exit codes: 0 ok, 1 a check failed (assert; inspect found an error),
        2 usage, 3 environment or app. Every command takes --json.
        After launching an app some other way, add --wait 10 so apvt waits for it.
        `apvt rules` lists what inspect checks and how to fix each.
        """

    func run() throws { print(Self.text) }
}

struct Skill: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print a SKILL.md that teaches a coding agent (Claude Code and others) to use apvt, or install it.",
        discussion: """
        apvt skill                 prints it
        apvt skill --install       writes .claude/skills/apvt/SKILL.md under the current folder
        apvt skill --install DIR   writes DIR/.claude/skills/apvt/SKILL.md
        """
    )

    @Flag(help: "Write the file instead of printing it.")
    var install = false
    @Argument(help: ArgumentHelp("With --install: the project folder (default: the current one).", valueName: "dir"))
    var dir: String?

    static let markdown = """
    ---
    name: apvt
    description: See and fix layout bugs of a running iOS Simulator or macOS app (cut off, truncated, overlapping, clipped, too small, broken Auto Layout), see or mock its HTTP requests and logs, and find SwiftUI views that re-evaluate too often or too slowly, with the apvt command line. Use when a SwiftUI, UIKit or AppKit screen looks wrong or feels slow, after changing UI code, when asked to check a screen, or to try a screen with other server data.
    ---

    # apvt

    apvt reads the live view tree of the app (frames in points) and reports layout mistakes as
    `@N` nodes, with how to fix each and, with `--source`, the code lines they probably come from.

    ## Loop

    1. `apvt run [-- app args]` in the folder of the .xcodeproj — builds (only error lines on
       failure) and launches with the agent. Or `apvt launch <App.app | bundle-id>` for a
       built app. Navigate with launch arguments or `apvt tap '#id'` / `apvt tap text:Settings`
       (it waits for the screen to settle). `apvt key cmd+s` / `apvt key tab esc down return`
       presses keys; `apvt tap '#row' --modifiers cmd` holds ⌘ (macOS also `--right`, and
       `--double` on both). `apvt shake` (iOS Simulator) shakes the device and names the
       `motionEnded` overrides that got it.
    2. `apvt inspect --source . --save before.json` — the issues. Read the `src` lines it prints
       first: they are where to change the code. Do not run `apvt rules`; inspect already says
       how to fix what it found.
    3. Fix the code, `apvt run` again.
       When the screen takes several taps to reach, write them once in a flow file and run
       `apvt flow <file>` after each fix instead (see below).
    4. `apvt verify --baseline before.json --source .` — fixed / still there / new, and where
       the old nodes are now. Repeat 2–4 until it says `no issues left`.

    ## When you need more

    - `apvt query @N` — one node: ancestors, modifiers, text metrics.
    - `apvt tree --root @N` — a subtree with frames (the whole tree is long).
    - `apvt screenshot shot.png` — the screen with issues outlined, if you need to look.
    - `apvt assert '#id' --visible --inside screen --min-width 44` — check an intent.
    - Several simulators or apps: add `--device <udid>` / `--app <bundle-id>`.

    ## Flows

    A YAML file with the steps to a screen and the checks, one apvt command per line:

    ```yaml
    app: dev.example.app        # or platform: macos; device: <simulator> when several are booted
    steps:
      - run -- -screen checkout # or: launch -- -screen checkout
      - tap '#email'            # quote selectors: # starts a comment
      - type "${EMAIL:-a@b.dev}" --submit
      - key tab cmd+s           # keys as on a hardware keyboard
      - assert '#total' --visible --inside screen
      - inspect
    ```

    `apvt flow checkout.yml` prints one ✓ / ✗ line per step. A failed check goes on; a step that
    cannot run (no match, a crash) stops the flow and prints its output (`apvt crash` next).
    Steps run in the file's folder. `--from N` / `--until N` run part of it.

    ## Network and logs

    - `apvt net` lists the app's HTTP requests since launch; `apvt net show <id>` shows one.
    - Try the screen with other data, no backend needed — then make the app send the request
      again (refresh, or `apvt launch`) and `apvt inspect`:
      `apvt net rewrite /api/feed --set 'items[*].title="A title long enough to wrap twice"'`,
      `apvt net mock /api/profile --json '{"name":"…"}'`, `apvt net fail /api/feed --error offline`.
      Rules stay (across relaunches) until `apvt net remove`.
    - `apvt net save run.har`, later `apvt net replay run.har --strict` — the same responses
      without the server (also a HAR exported from Proxyman or a browser).
    - `apvt logs --level error` — what the app logged (os_log, Logger, NSLog, print).
    - When `inspect` mentions failed requests, logged errors or hangs, look there before the layout.

    ## Crashes and hangs

    - `apvt crash` — after the app dies: the cause, the app's frame with file:line, and what it
      printed and requested just before. `apvt tap` / `apvt type` say at once when the app crashed.
    - `apvt logs --level hang` — the main thread blocked for a second or more, and in which of
      the app's functions.

    ## Performance (SwiftUI)

    - `apvt perf` — measures 3 s (`--for N`): slow frames, the app's view types by body
      evaluations, and findings with fixes: `slow-body` (a body slower than a frame),
      `over-invalidation` (many instances re-evaluated with the same result: pass values or use
      @Observable), `slow-frames` (and the likely body).
    - `apvt perf -- apvt tap '#refresh'` measures while a command runs; `apvt perf start` /
      `apvt perf stop` around anything. Fix, `apvt run`, measure again and compare.
    - The counts come from a private SwiftUI API: treat over-invalidation as a hint (exact on
      macOS, approximate in the simulator).

    ## What it does not check

    Contrast, colors, Dynamic Type sizes other than the current one, other screens, logic.
    `no issues found` means none of its rules fired on this screen, nothing more.
    """

    func run() throws {
        guard install else { print(Self.markdown); return }
        let root = URL(fileURLWithPath: dir ?? FileManager.default.currentDirectoryPath)
        let folder = root.appending(path: ".claude/skills/apvt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.markdown.write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        } catch {
            throw APVTError(.io, "could not write \(folder.path)/SKILL.md", why: error.localizedDescription)
        }
        print("wrote \(folder.path)/SKILL.md")
    }
}

// MARK: - Shared options

struct TargetOptions: ParsableArguments {
    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?

    @Option(help: "Bundle id (or process name, or pid) of the app. Default: the only running app that has the agent, in a simulator or on the Mac.")
    var app: String?

    @Option(help: ArgumentHelp("macOS: the window to look at, by number (1 is the frontmost) or title. Default: the key window.", valueName: "number|title"))
    var window: String?

    @Option(help: ArgumentHelp("Read a snapshot saved with --save instead of asking the running app.", valueName: "file.json"))
    var snapshot: String?

    @Option(help: ArgumentHelp("Wait up to this many seconds for the app's agent to appear, e.g. right after launching it.", valueName: "seconds"))
    var wait: Double = 0

    @Option(help: ArgumentHelp("ios-simulator or macos. Default: wherever the one answering app is.", valueName: "platform"))
    var platform: String?

    @Flag(help: "Wait (up to 5s) until no request is running and the layout stops changing, then look: after a launch, a tap or a reload.")
    var settle = false

    var target: Target {
        var t = Target(device: device, app: app, snapshotFile: snapshot, wait: wait, platform: platform, window: window)
        t.settle = settle ? 5 : 0
        return t
    }
}

struct JSONFlag: ParsableArguments {
    @Flag(help: "Print JSON instead of text.")
    var json = false
}

/// Runs a command body; errors become the agent-friendly text (or JSON) and an exit code.
func run(json: Bool, _ body: () throws -> Int32) throws {
    do {
        let code = try body()
        if code != 0 { throw ExitCode(code) }
    } catch let error as APVTError {
        if json {
            printJSON(error.json)
        } else {
            FileHandle.standardError.write(Data((error.description + "\n").utf8))
        }
        throw ExitCode(error.exitCode)
    }
}

func printJSON(_ object: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(value) {
        print(String(decoding: data, as: UTF8.self))
    }
}

/// `--rule` names, or the rules that apply on the snapshot's platform when none is given.
func parseRules(_ names: [String], platform: String) throws -> Set<Rule> {
    guard !names.isEmpty else { return Rule.defaults(for: platform) }
    var rules = Set<Rule>()
    for name in names.flatMap({ $0.split(separator: ",").map(String.init) }) {
        guard let rule = Rule(rawValue: name) else {
            throw APVTError(.usage, "unknown rule \"\(name)\"", fix: ["rules: " + Rule.allCases.map(\.rawValue).joined(separator: ", ")])
        }
        rules.insert(rule)
    }
    return rules
}

// MARK: - setup / teardown / status

struct Setup: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "iOS Simulator: make apps launched on it from now on load the apvt agent (apvt launch does this itself).",
        discussion: """
        Builds the agent for the simulator (first run, a few seconds; cached), then sets \
        DYLD_INSERT_LIBRARIES in the simulator's launchd so every app launched afterwards — by \
        simctl or the home screen — loads it. Apps already running must be \
        relaunched. Lasts until the simulator shuts down.

        Xcode's Run passes its own DYLD_INSERT_LIBRARIES (Main Thread Checker), which replaces \
        launchd's, so an app Xcode starts has no agent. Either relaunch it with \
        `xcrun simctl launch <udid> <bundle-id>`, or give the launch the variables of \
        `apvt launch-env` (Xcode MCP DeviceInteractionInstallAndRun's environmentVariables, or \
        the scheme's Run environment).
        """
    )

    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?
    @Flag(help: "Rebuild the agent even if a cached build exists.")
    var rebuild = false
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let report = try Session.platform("ios-simulator").setup(SetupOptions(device: device, rebuild: rebuild))
            if output.json { printJSON(report); return 0 }
            print("set up \(report.device):")
            report.actions.forEach { print("- \($0)") }
            print("next:")
            report.next.forEach { print("- \($0)") }
            return 0
        }
    }
}

struct Teardown: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "iOS Simulator: undo apvt setup; apps launched from now on run without the agent.")

    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let report = try Session.platform("ios-simulator").teardown(SetupOptions(device: device))
            if output.json { printJSON(report); return 0 }
            print("tore down \(report.device):")
            report.actions.forEach { print("- \($0)") }
            return 0
        }
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show booted simulators, whether they are set up, and which apps (simulator and macOS) have the agent.")

    @Option(help: "Simulator name or UDID. Default: every booted simulator.")
    var device: String?
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let status = try Session.status(device: device)
            if output.json { printJSON(status); return 0 }
            if status.devices.isEmpty { print("no booted simulator (xcrun simctl boot <udid>)") }
            for d in status.devices {
                print("\(d.name) (\(d.runtime), \(d.udid)): \(d.setUp ? "set up" : "NOT set up — run apvt setup")")
                for a in d.agents {
                    print("  agent: \(a.bundleId) (\(a.name), pid \(a.pid), loaded by \(a.loadedBy)\(a.swiftUIDebug ? "" : ", SwiftUI debug off"))")
                }
                for bundle in d.appsWithoutAgent {
                    print("  running without agent: \(bundle) — relaunch: xcrun simctl terminate \(d.udid) \(bundle) && xcrun simctl launch \(d.udid) \(bundle)")
                }
                if d.agents.isEmpty && d.appsWithoutAgent.isEmpty { print("  no user app running") }
            }
            if let agents = status.agents {
                print("macOS:")
                for a in agents {
                    print("  agent: \(a.bundleId) (\(a.name), pid \(a.pid), loaded by \(a.loadedBy)\(a.transport == "pipe" ? ", sandboxed: pipes" : "")\(a.swiftUIDebug ? "" : ", SwiftUI debug off"))")
                }
                if agents.isEmpty { print("  no app with the agent (apvt launch path/to/MyApp.app starts one)") }
            }
            // Crashes of the last hour, the latest run of each app only.
            var seen = Set<String>()
            let crashes = Flight.all().filter { seen.insert($0.app).inserted }
                .filter { $0.crashed && !$0.running && Date().timeIntervalSince($0.modified) < 3600 }
            for crash in crashes { print("crashed: \(CrashFormatter.short(crash)) · apvt crash --app \(crash.app)") }
            if status.oldLLDBHook { print("an old apvt hook is still in ~/.lldbinit or ~/.lldbinit-Xcode: apvt teardown (or apvt setup) removes it") }
            print("agent build: \(status.agentBuild ?? "not built yet")")
            return 0
        }
    }
}

struct LaunchEnv: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "launch-env",
        abstract: "Print the environment variables that make an app launched by Xcode load the agent.",
        discussion: """
        For launches apvt does not make itself: Xcode's Run and Xcode MCP. Pass these variables \
        to that launch — in the scheme's Run > Environment Variables, or as Xcode MCP's \
        environmentVariables (--xcode adds "$(inherited)": "" to keep the scheme's own). The app \
        then runs under Xcode, with its console, and answers apvt.

        Without an argument: the iOS Simulator (Xcode passes its own DYLD_INSERT_LIBRARIES, which \
        replaces the one apvt setup puts into launchd). Builds the agent if needed and turns on \
        the simulator's application accessibility; launchd is left alone.

        With a macOS .app: the variables for that app — the agent signed for the app's team when \
        its Hardened Runtime asks for it, and for a sandboxed app a sandbox extension token \
        (valid until the Mac restarts; print the variables again after that).
        """
    )

    @Argument(help: ArgumentHelp("A built macOS .app: print the variables for launching that app. Without it: for iOS Simulator apps.", valueName: "App.app"))
    var app: String?
    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?
    @Option(help: ArgumentHelp("macOS: sign the agent with this code signing identity instead of the one apvt picks.", valueName: "name|hash"))
    var identity: String?
    @Flag(help: "Print KEY=value lines instead of JSON.")
    var shell = false
    @Flag(help: "Print the JSON on one line, for calls made through a shell wrapper or a tool argument.")
    var compact = false
    @Flag(help: ArgumentHelp("Add \"$(inherited)\": \"\" so the JSON can be passed as-is to Xcode MCP's environmentVariables, keeping the scheme's own variables."))
    var xcode = false

    func run() throws {
        try apvt.run(json: !shell) {
            var env = try Session.launchEnvironment(app: app, device: device, identity: identity)
            if xcode { env["$(inherited)"] = "" }
            if shell {
                // Quoted where the shell would read something else into it (a sandbox token holds ";").
                let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:=+,@%")
                env.keys.sorted().forEach { key in
                    let value = env[key]!
                    let quoted = value.unicodeScalars.allSatisfy(plain.contains) ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    print("\(key)=\(quoted)")
                }
            } else if compact {
                let data = try JSONSerialization.data(withJSONObject: env, options: [.sortedKeys, .withoutEscapingSlashes])
                print(String(decoding: data, as: UTF8.self))
            } else {
                printJSON(env)
            }
            return 0
        }
    }
}

// MARK: - launch

struct Launch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start (or restart) an app with the apvt agent in it, and wait until the agent answers.",
        discussion: """
        <app> is a built .app — a macOS app or an iOS Simulator app, told apart by its \
        Info.plist — or the bundle id of an app already installed on the booted simulator. A \
        running instance is terminated first, so the app always starts with the current agent. \
        Arguments after -- go to the app.

        macOS: the agent is loaded through DYLD_INSERT_LIBRARIES. A Debug build works as Xcode \
        makes it; with the Hardened Runtime the agent is signed with the certificate of the \
        app's team from your keychain (--identity picks another), and a sandboxed app gets a \
        sandbox extension so its agent can answer. An app that can never load it (Hardened \
        Runtime without get-task-allow: a release build) is not launched; the error says how to \
        build one that can.

        iOS Simulator: runs apvt setup on the simulator when it has not been, installs the .app \
        when given one, then launches the app with simctl.

        EXAMPLES
          apvt launch build/Debug/MyMacApp.app
          apvt launch DerivedData/…/Debug-iphonesimulator/MyApp.app -- -screen profile
          apvt launch com.example.MyApp --device "iPhone 17 Pro"
        """
    )

    @Argument(help: ArgumentHelp("A built .app (macOS or iOS Simulator), or the bundle id of an app installed on the simulator.", valueName: "app"))
    var app: String
    @Argument(parsing: .postTerminator, help: ArgumentHelp("Arguments for the app, after --.", valueName: "app-argument"))
    var arguments: [String] = []
    @Option(help: "Simulator name or UDID. Default: the only booted simulator.")
    var device: String?
    @Option(help: ArgumentHelp("Give up when the agent has not answered after this many seconds.", valueName: "seconds"))
    var wait: Double = 15
    @Option(help: ArgumentHelp("macOS: sign the agent with this code signing identity instead of the one apvt picks.", valueName: "name|hash"))
    var identity: String?
    @Flag(help: "Rebuild the agent even if a cached build exists.")
    var rebuild = false
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let report = try Session.launch(LaunchOptions(app: app, device: device, arguments: arguments, wait: wait, identity: identity, rebuild: rebuild))
            if output.json { printJSON(report); return 0 }
            print("launched \(report.agent.title) · \(report.agent.place); its agent answers")
            report.actions.forEach { print("- \($0)") }
            print("next:")
            report.next.forEach { print("- \($0)") }
            return 0
        }
    }
}

// MARK: - type

struct TypeText: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Type text into the text field that has keyboard focus in the app.",
        discussion: """
        Tap or click the field first (with the tool that drives the simulator or the Mac), \
        then: apvt type "hello". The agent inserts the text as the keyboard does (UIKeyInput; \
        on macOS NSTextInputClient), so SwiftUI bindings, delegates and .onChange see it. \
        --replace clears the field first; --submit presses Return afterwards \
        (textFieldShouldReturn, the field's action, SwiftUI .onSubmit). Prints the field and its \
        value afterwards. Faster and more reliable than pressing keys one by one, and \
        independent of the keyboard layout.
        """
    )

    @Argument(help: "The text to type. Use \"\" with --submit to press Return only.")
    var text: String
    @Flag(help: "Replace the field's text instead of inserting at the cursor.")
    var replace = false
    @Flag(help: "Press Return after typing.")
    var submit = false
    @OptionGroup var target: TargetOptions
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let (response, agent) = try Session.type(target.target, text: text, replace: replace, submit: submit)
            if output.json { printJSON(response); return 0 }
            print("typed into \(response.focused ?? "?") of \(agent.title)")
            print("value: \(response.value.map { "\"\($0)\"" } ?? "-")")
            if submit { print("focus after Return: \(response.focusedAfter ?? "none (editing ended)")") }
            return 0
        }
    }
}

// MARK: - inspect

struct Inspect: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Report layout issues on the app's current screen (macOS: in its key window).",
        discussion: """
        Each issue names a node (@N, as in apvt tree / query) and its frame in points, and ends \
        with how to fix that kind of issue in SwiftUI and UIKit / AppKit. Run `apvt rules` for \
        the list. A macOS app is inspected one window at a time: the key window, or the one \
        --window names; the first line lists the others.
        """
    )

    @OptionGroup var target: TargetOptions
    @Option(name: .customLong("rule"), help: ArgumentHelp("Only these rules (repeatable or comma-separated).", valueName: "name"))
    var rules: [String] = []
    @Option(name: .customLong("ignore"), help: ArgumentHelp("Leave out a rule's issues on the nodes a selector matches, such as a title meant to end in \"…\": 'truncated:#title' (repeatable).", valueName: "rule:selector"))
    var ignore: [String] = []
    @Option(help: "Show at most this many issues (0 = all).")
    var limit: Int = 40
    @Option(help: ArgumentHelp("Exit 1 when an issue of this severity (or worse) is found: error, warning, never.", valueName: "severity"))
    var failOn: String = "error"
    @Option(help: "Smallest tappable size in points for small-target.")
    var minTarget: Double = 24
    @Option(help: ArgumentHelp("Also save the snapshot as JSON (for --snapshot later, or diffing).", valueName: "file.json"))
    var save: String?
    @Option(help: ArgumentHelp("Also write a screenshot with the issues outlined.", valueName: "file.png"))
    var annotate: String?
    @OptionGroup var source: SourceOption
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let (s, connection) = try Session.snapshot(target.target)
            var analyzer = Analyzer()
            analyzer.rules = try parseRules(rules, platform: s.snapshot.platform)
            analyzer.minimumTarget = minTarget
            let ignore = try ignore.map(IgnoredIssue.init)
            let (kept, dropped) = IgnoredIssue.split(analyzer.analyze(s), by: ignore, in: s)
            let issues = try source.annotate(kept, in: s)
            if let save { try Session.save(s.snapshot, to: save) }
            if let annotate {
                guard let connection else { throw APVTError(.usage, "--annotate needs a running app, not --snapshot") }
                try writeAnnotated(connection, window: windowOf(s, target), s, issues, path: annotate, outline: .issues)
            }
            var report = InspectReport(s, issues: issues)
            if !ignore.isEmpty {
                report.ignored = dropped
                report.notes += IgnoredIssue.notes(ignore, dropped: dropped, in: s)
            }
            if output.json {
                printJSON(report)
            } else {
                print(InspectReport.header(s.snapshot))
                print(report.text(limit: limit == 0 ? nil : limit))
                if let annotate { print("annotated screenshot: \(annotate)") }
            }
            return try exitStatus(failOn: failOn, issues)
        }
    }
}

func exitStatus(failOn: String, _ issues: [Issue]) throws -> Int32 {
    switch failOn {
    case "never": return 0
    case "warning": return issues.isEmpty ? 0 : 1
    case "error": return issues.contains { $0.severity == .error } ? 1 : 0
    default: throw APVTError(.usage, "--fail-on takes error, warning or never")
    }
}

struct SourceOption: ParsableArguments {
    @Option(help: ArgumentHelp("The app's source folder: each issue names the lines it probably comes from (identifier and text literals, modifiers, constraints). Default: $APVT_SOURCE.", valueName: "dir"))
    var source: String?

    func annotate(_ issues: [Issue], in s: IndexedSnapshot) throws -> [Issue] {
        guard let dir = source ?? ProcessInfo.processInfo.environment["APVT_SOURCE"], !dir.isEmpty else { return issues }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw APVTError(.usage, "--source \(dir) is not a folder", fix: ["--source .   # the folder with the app's .swift files"])
        }
        return SourceIndex(root: dir).annotate(issues, in: s)
    }
}

// MARK: - verify

struct Verify: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "After a fix: compare the app now with a snapshot saved before it — fixed, still there, new.",
        discussion: """
        Save a snapshot before you change the code, then verify after rebuilding and relaunching:
          apvt inspect --save before.json
          … fix, rebuild, apvt launch …
          apvt verify --baseline before.json
        Issues and nodes are matched by type, identifier and text (@N numbers change between \
        snapshots). Prints each fixed, remaining and new issue, and where the nodes of the old \
        issues are now, so no before/after screenshot is needed. Exits 1 when errors are left \
        (--fail-on).
        """
    )

    @OptionGroup var target: TargetOptions
    @Option(help: ArgumentHelp("The snapshot from before the fix (apvt inspect --save).", valueName: "file.json"))
    var baseline: String
    @Option(name: .customLong("rule"), help: ArgumentHelp("Only these rules (repeatable or comma-separated).", valueName: "name"))
    var rules: [String] = []
    @Option(name: .customLong("ignore"), help: ArgumentHelp("Leave out a rule's issues on the nodes a selector matches, such as a title meant to end in \"…\": 'truncated:#title' (repeatable).", valueName: "rule:selector"))
    var ignore: [String] = []
    @Option(help: "Show at most this many lines per group (0 = all).")
    var limit: Int = 40
    @Option(help: ArgumentHelp("Exit 1 when an issue of this severity (or worse) is left: error, warning, never.", valueName: "severity"))
    var failOn: String = "error"
    @Option(help: ArgumentHelp("Also save the current snapshot (the baseline of the next fix).", valueName: "file.json"))
    var save: String?
    @OptionGroup var source: SourceOption
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            // Before --save, which may be writing over the baseline.
            let ignore = try ignore.map(IgnoredIssue.init)
            if let numbered = ignore.first(where: { $0.selector.isRef }) {
                throw APVTError(.usage, "--ignore '\(numbered)' names a node by number", why: "@N numbers change between snapshots, so it could be another node in the baseline",
                                fix: ["--ignore '\(numbered.rule.rawValue):#<identifier>'   # or text:<part of its text>"])
            }
            let (before, _) = try Session.snapshot(Target(device: nil, app: nil, snapshotFile: baseline))
            let (after, _) = try Session.snapshot(target.target)
            if let save { try Session.save(after.snapshot, to: save) }
            var analyzer = Analyzer(for: after.snapshot)
            if !rules.isEmpty { analyzer.rules = try parseRules(rules, platform: after.snapshot.platform) }
            let oldIssues = IgnoredIssue.split(analyzer.analyze(before), by: ignore, in: before).kept
            let (kept, dropped) = IgnoredIssue.split(analyzer.analyze(after), by: ignore, in: after)
            let newIssues = try source.annotate(kept, in: after)
            var report = VerifyReport(before: before, beforeIssues: oldIssues, after: after, afterIssues: newIssues)
            if !ignore.isEmpty { report.notes = IgnoredIssue.notes(ignore, dropped: dropped, in: after) }
            if output.json {
                printJSON(report)
            } else {
                print(InspectReport.header(after.snapshot))
                print(report.text(limit: limit == 0 ? nil : limit))
                for note in report.notes ?? [] { print("note: \(note)") }
            }
            return try exitStatus(failOn: failOn, newIssues)
        }
    }
}

/// The window a snapshot was taken of, so a screenshot that follows shows the same one even if
/// the key window changed in between.
func windowOf(_ s: IndexedSnapshot, _ target: TargetOptions) -> String? {
    target.window ?? s.snapshot.window.map { String($0.index) }
}

func writeAnnotated(_ connection: Connection, window: String?, _ s: IndexedSnapshot, _ issues: [Issue],
                    path: String, outline: Annotator.Outline) throws {
    let raw = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "apvt-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: raw) }
    try connection.platform.screenshot(of: connection.agent, window: window, to: raw)
    try Annotator.annotate(screenshot: raw, output: URL(fileURLWithPath: path), snapshot: s, issues: issues, outline: outline)
}

// MARK: - tree / query

struct Tree: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the view tree with frames (UIKit / AppKit and SwiftUI), numbered @N.",
        discussion: """
        Lines read `@N Type #identifier "text" (x,y wxh) [SwiftUI modifiers] {traits} !issues`. \
        Private framework views are omitted (their children are kept), system chrome (navigation \
        bar, keyboard; a Mac window's title bar) and what a hidden view holds are folded, and same-frame chains \
        print as `A > B`. --all shows everything.
        """
    )

    @OptionGroup var target: TargetOptions
    @Flag(help: "Include private views and system chrome.")
    var all = false
    @Option(help: "Stop this many levels below the root.")
    var depth: Int?
    @Option(help: ArgumentHelp("Print only the subtree of the first node this selector matches.", valueName: "selector"))
    var root: String?
    @Option(help: ArgumentHelp("Also save the snapshot as JSON.", valueName: "file.json"))
    var save: String?
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let (s, _) = try Session.snapshot(target.target)
            if let save { try Session.save(s.snapshot, to: save) }
            if output.json {
                printJSON(s.snapshot)
                return 0
            }
            var formatter = TreeFormatter()
            formatter.showAll = all
            formatter.maxDepth = depth
            if let root {
                let selector = try NodeSelector(root)
                guard let first = selector.select(in: s, includeSystem: all).first else {
                    throw APVTError(.usage, "no node matches \(root)", fix: ["apvt tree   # without --root, to find it"])
                }
                formatter.root = first.ref
            }
            print(InspectReport.header(s.snapshot))
            print(formatter.format(s, issues: Analyzer(for: s.snapshot).analyze(s)))
            for note in s.snapshot.notes { print("note: \(note)") }
            return 0
        }
    }
}

struct Query: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show the nodes a selector matches: frame, ancestors, text metrics, issues.",
        discussion: "Selectors: @12, #identifier, text:Sub, text=\"Exact\", type:Button, role:text; join terms with commas."
    )

    @OptionGroup var target: TargetOptions
    @Argument(help: "What to find, e.g. #follow, text:Follow, type:Text,text:Inbox, @12.")
    var selector: String
    @Flag(help: "Also match system chrome and private views.")
    var includeSystem = false
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let sel = try NodeSelector(selector)
            let (s, _) = try Session.snapshot(target.target)
            let issues = Analyzer(for: s.snapshot).analyze(s)
            let matches = sel.select(in: s, includeSystem: includeSystem)
            if output.json {
                printJSON(matches.map { e -> QueryMatch in
                    QueryMatch(ref: e.ref, node: e.node, ancestors: e.ancestors, children: e.childRefs, hidden: e.hidden,
                               issues: issues.filter { $0.ref == e.ref || $0.related.contains(e.ref) })
                })
            } else {
                print(QueryFormatter.text(matches, in: s, issues: issues))
            }
            return matches.isEmpty ? 1 : 0
        }
    }
}

struct QueryMatch: Encodable {
    var ref: Int
    var node: Node
    var ancestors: [Int]
    var children: [Int]
    var hidden: Bool
    var issues: [Issue]
}

// MARK: - assert

struct Assert: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check that views are where you meant them to be. Exit 1 if any check fails.",
        discussion: """
        Every node the selector matches is checked; with no checks, assert checks that it exists. \
        References (--inside, --align-*, --left-of, …) are a selector that matches exactly one \
        node, or `screen` / `safe-area` (macOS: `window`). Sizes take an operator: 150, ">=44", "<=100".

        EXAMPLES
          apvt assert '#follow' --visible --inside screen --min-width 44
          apvt assert 'type:Text,text:Inbox' --not-truncated --no-overlap
          apvt assert '#plan-free' --same-width '#plan-pro' \\
            --align-top '#plan-pro' --left-of '#plan-pro' --spacing 12
          apvt assert 'type:Button' --count 3
        """
    )

    @OptionGroup var target: TargetOptions
    @Argument(help: "The nodes to check.")
    var selector: String

    @Option(help: "Exactly this many nodes match.") var count: Int?
    @Flag(help: "On screen (macOS: inside the window), not hidden, not clipped, not zero-sized.") var visible = false
    @Option(help: ArgumentHelp("Frame lies within screen (macOS: window), safe-area, or a node.", valueName: "ref")) var inside: [String] = []
    @Flag(help: "No truncated / squeezed / clipped issue on it.") var notTruncated = false
    @Flag(help: "Overlaps no other text or control.") var noOverlap = false
    @Flag(help: "No issue of any rule on it.") var noIssues = false
    @Option(help: ArgumentHelp("Width, e.g. 150 or \">=44\".", valueName: "size")) var width: String?
    @Option(help: ArgumentHelp("Height, e.g. 44 or \"<=100\".", valueName: "size")) var height: String?
    @Option(help: ArgumentHelp("Same as --width \">=N\".", valueName: "N")) var minWidth: Double?
    @Option(help: ArgumentHelp("Same as --height \">=N\".", valueName: "N")) var minHeight: Double?
    @Option(help: ArgumentHelp("Left edges equal.", valueName: "ref")) var alignLeading: [String] = []
    @Option(help: ArgumentHelp("Right edges equal.", valueName: "ref")) var alignTrailing: [String] = []
    @Option(help: ArgumentHelp("Top edges equal.", valueName: "ref")) var alignTop: [String] = []
    @Option(help: ArgumentHelp("Bottom edges equal.", valueName: "ref")) var alignBottom: [String] = []
    @Option(help: ArgumentHelp("Horizontal centers equal.", valueName: "ref")) var alignCenterX: [String] = []
    @Option(help: ArgumentHelp("Vertical centers equal.", valueName: "ref")) var alignCenterY: [String] = []
    @Option(help: ArgumentHelp("Width equal to the reference's.", valueName: "ref")) var sameWidth: [String] = []
    @Option(help: ArgumentHelp("Height equal to the reference's.", valueName: "ref")) var sameHeight: [String] = []
    @Option(help: ArgumentHelp("Entirely left of the reference.", valueName: "ref")) var leftOf: [String] = []
    @Option(help: ArgumentHelp("Entirely right of the reference.", valueName: "ref")) var rightOf: [String] = []
    @Option(help: ArgumentHelp("Entirely above the reference.", valueName: "ref")) var above: [String] = []
    @Option(help: ArgumentHelp("Entirely below the reference.", valueName: "ref")) var below: [String] = []
    @Option(help: ArgumentHelp("With --left-of/--right-of/--above/--below: the gap, e.g. 12 or \">=8\".", valueName: "size")) var spacing: String?
    @Option(help: "Points of slack for equality checks.") var tolerance: Double = 0.5
    @Flag(help: "Also match system chrome and private views.") var includeSystem = false
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let sel = try NodeSelector(selector)
            var spec = AssertionSpec()
            spec.count = count
            spec.visible = visible
            spec.inside = try inside.map(AssertionSpec.Reference.init)
            spec.notTruncated = notTruncated
            spec.noOverlap = noOverlap
            spec.noIssues = noIssues
            spec.width = try width.map(AssertionSpec.Comparison.init) ?? minWidth.map { try AssertionSpec.Comparison(">=\($0)") }
            spec.height = try height.map(AssertionSpec.Comparison.init) ?? minHeight.map { try AssertionSpec.Comparison(">=\($0)") }
            let alignments: [(AssertionSpec.Edge, [String])] = [(.leading, alignLeading), (.trailing, alignTrailing), (.top, alignTop),
                                                                  (.bottom, alignBottom), (.centerX, alignCenterX), (.centerY, alignCenterY)]
            for (edge, refs) in alignments {
                for r in refs { spec.aligned.append((edge, try AssertionSpec.Reference(r))) }
            }
            spec.sameWidth = try sameWidth.map(AssertionSpec.Reference.init)
            spec.sameHeight = try sameHeight.map(AssertionSpec.Reference.init)
            let directions: [(AssertionSpec.Direction, [String])] = [(.leftOf, leftOf), (.rightOf, rightOf), (.above, above), (.below, below)]
            for (direction, refs) in directions {
                for r in refs { spec.relative.append((direction, try AssertionSpec.Reference(r))) }
            }
            spec.spacing = try spacing.map(AssertionSpec.Comparison.init)
            spec.tolerance = tolerance

            let (s, _) = try Session.snapshot(target.target)
            let issues = Analyzer(for: s.snapshot).analyze(s)
            let results = try Assertions.evaluate(spec, selector: sel, in: s, issues: issues, includeSystem: includeSystem)
            let failed = results.filter { !$0.passed }
            if output.json {
                printJSON(AssertReport(passed: failed.isEmpty, results: results))
            } else {
                for r in results {
                    print("\(r.passed ? "PASS" : "FAIL") \(r.node): \(r.check) — \(r.detail)")
                }
                print(failed.isEmpty ? "all \(results.count) check(s) passed" : "\(failed.count) of \(results.count) check(s) failed")
            }
            return failed.isEmpty ? 0 : 1
        }
    }
}

struct AssertReport: Encodable {
    var passed: Bool
    var results: [AssertionResult]
}

// MARK: - screenshot

struct Screenshot: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Save a screenshot (iOS: the screen; macOS: the window) with issues outlined and labelled @N (red: error, orange: warning).",
        discussion: "Dashed outlines are the other nodes an issue involves. --outline all also boxes every visible element in blue with its @N."
    )

    @OptionGroup var target: TargetOptions
    @Argument(help: "Where to write the PNG.")
    var path: String
    @Option(help: "issues (default) or all.")
    var outline: String = "issues"
    @Flag(help: "Do not draw anything; the plain screenshot.")
    var plain = false
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            guard target.snapshot == nil else { throw APVTError(.usage, "screenshot needs a running app, not --snapshot") }
            let connection = try Session.connect(target.target)
            if plain {
                try connection.platform.screenshot(of: connection.agent, window: target.window, to: URL(fileURLWithPath: path))
                if output.json { printJSON(["path": path]) } else { print("wrote \(path)") }
                return 0
            }
            guard let mode = Annotator.Outline(rawValue: outline) else {
                throw APVTError(.usage, "--outline takes issues or all")
            }
            let s = IndexedSnapshot(try connection.snapshot(window: target.window))
            let issues = Analyzer(for: s.snapshot).analyze(s)
            try writeAnnotated(connection, window: windowOf(s, target), s, issues, path: path, outline: mode)
            if output.json {
                printJSON(["path": path, "issues": issues.count] as [String: Any])
            } else {
                print("wrote \(path) (\(issues.count) issue\(issues.count == 1 ? "" : "s") outlined; points × \(Describe.number(s.snapshot.screen.scale)) = pixels)")
                for issue in issues.prefix(20) {
                    print("  @\(issue.ref.map(String.init) ?? "-") \(issue.rule.rawValue)")
                }
            }
            return 0
        }
    }
}

// MARK: - rules / debug

struct Rules: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List what apvt inspect checks, and how to fix each.")
    @Option(help: ArgumentHelp("ios-simulator (default) or macos: the rules as they apply there.", valueName: "platform"))
    var platform: String = Snapshot.iOSSimulator
    @OptionGroup var output: JSONFlag

    func run() throws {
        try apvt.run(json: output.json) {
            let platform = try Session.platform(platform).id
            if output.json {
                printJSON(Rule.allCases.map { rule -> [String: Any] in
                    ["rule": rule.rawValue, "summary": rule.summary(for: platform), "fix": rule.hint(for: platform),
                     "default": rule.applies(to: platform), "notOnMacOS": !rule.applies(to: Snapshot.macOS)]
                })
                return 0
            }
            for rule in Rule.allCases {
                let off = rule.applies(to: platform) ? "" : " [off here]"
                print("\(rule.rawValue)\(off): \(rule.summary(for: platform))\n  fix: \(rule.hint(for: platform))")
            }
            if platform == Snapshot.macOS {
                print("macOS: frames and the screen-edge rules (offscreen, wider-than-screen) are measured against the window being looked at.")
            } else {
                let off = Rule.allCases.filter { !$0.applies(to: Snapshot.macOS) }.map(\.rawValue).joined(separator: ", ")
                print("macOS apps: \(off) are off by default (--rule turns one on), and the screen-edge rules measure against the window. apvt rules --platform macos shows the wording used there.")
            }
            return 0
        }
    }
}

struct Debug: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Diagnostics for apvt itself: raw SwiftUI debug data, a class's selectors.",
        subcommands: [SwiftUIRaw.self, Methods.self]
    )

    struct SwiftUIRaw: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "swiftui-raw", abstract: "Write every hosting view's raw makeViewDebugData JSON.")
        @OptionGroup var target: TargetOptions
        @Argument(help: "Where to write the JSON.") var path: String

        func run() throws {
            try apvt.run(json: false) {
                let connection = try Session.connect(target.target)
                let data = try connection.platform.rawRequest(AgentRequest(cmd: "swiftui-raw", window: target.window), to: connection.agent)
                try data.write(to: URL(fileURLWithPath: path))
                print("wrote \(path) (\(data.count) bytes)")
                return 0
            }
        }
    }

    struct Methods: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the selectors a class has inside the app (for porting to a new OS).")
        @OptionGroup var target: TargetOptions
        @Argument(help: "Class name.") var className: String
        @Option(help: "Only selectors containing this.") var match: String?

        func run() throws {
            try apvt.run(json: false) {
                let connection = try Session.connect(target.target)
                let data = try connection.platform.rawRequest(AgentRequest(cmd: "methods", className: className, match: match), to: connection.agent)
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                (object?["methods"] as? [String] ?? []).forEach { print($0) }
                return 0
            }
        }
    }
}
