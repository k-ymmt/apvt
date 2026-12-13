# apvt — Apple Platform View Tester

`apvt` lets an AI agent (or you) see what an app's views really look like: the live view tree
of an app running in the **iOS Simulator** or of a **macOS app** — UIKit, AppKit and SwiftUI
views alike, with frames in points — and the layout mistakes in it. The app needs **no code
changes**: a small agent library is loaded into it at launch.

```text
$ apvt inspect
APVTSample (dev.apvt.sample, pid 32556) · iPhone 17 Pro, iOS 27.0 · screen 402x874pt @3x, safe area top 62 bottom 34
4 errors, 0 warnings:
E wider-than-screen: @14 .frame (-22.7,116 447.3x724) is 447.3pt wide; the screen is 402pt; 2 visible element(s) end up past the edge. Fixed-size children: @22 .fixedSize 279.3pt
E squeezed: @27 HStack "Follow" (380.7,155 0x130.3) (inside @25 Button #follow label:"Follow") has no width, but the word "Follow" needs 49pt: its characters wrap one per line or are not drawn
E offscreen: @29 RoundedRectangle (-6.7,132 415.3x176.3) is cut off: 6.7pt past the left edge, 6.7pt past the right edge
E offscreen: @30 Text "Recent posts" (-6.7,324.3 124.7x26.3) is cut off: 6.7pt past the left edge
how to fix:
- …
next: apvt query @14   # the node, its ancestors and metrics · apvt tree · apvt screenshot <file.png>
```

On the Mac the same report is about one window:

```text
$ apvt launch build/Debug/APVTMacSample.app -- -screen profile && apvt inspect
APVTMacSample (dev.apvt.macsample, pid 38447) · macOS 27.0.1 · window 1 "Profile card" 420x552pt @2x at (525,200)
6 errors, 0 warnings:
E wider-than-screen: @9 .padding (-34,32 488x520) is 488pt wide; the window is 420pt; 5 visible element(s) end up past the edge. Fixed-size children: @16 .fixedSize 334pt
E offscreen: @19 Button #follow label:"Follow" (412,80 10x24) is cut off: 2pt past the right edge
…
```

## Install

Requires macOS 15+, Xcode (with the iOS Simulator platform for simulator apps), Swift 6.2+ (the
agent uses `@section`).

With Homebrew:

```bash
brew install k-ymmt/tap/apvt
```

From a release (a universal binary for Apple silicon and Intel):

```bash
curl -fsSL https://github.com/k-ymmt/apvt/releases/latest/download/apvt-macos.tar.gz | tar xz
mv apvt /usr/local/bin/   # or anywhere on PATH
```

The binary is not notarized: download it with `curl` as above (a browser download is quarantined
and blocked by Gatekeeper; `xattr -d com.apple.quarantine apvt` lifts that).

From source:

```bash
swift build -c release
cp .build/release/apvt /usr/local/bin/   # or anywhere on PATH
```

The binary carries the agent's sources and builds the agent for the simulator, or for macOS,
on first use (a few seconds, cached under `~/Library/Caches/apvt/`).

## Use

```bash
apvt run                   # build the .xcodeproj / .xcworkspace here and launch the app with the agent
apvt launch path/to/MyApp.app   # start a built app with the agent: a macOS .app, a simulator .app,
                                # or the bundle id of an app installed on the booted simulator
apvt tap '#settings'       # tap (macOS: click) a node, then wait until the screen settles
apvt inspect               # issues on the current screen (macOS: in the key window)
apvt query @14             # one node: ancestors, text metrics, issues
apvt tree                  # the view tree with frames
apvt assert '#follow' --visible --inside screen --min-width 44
apvt screenshot shot.png   # issues outlined and labelled @N
apvt rules                 # what inspect checks and how to fix each
apvt type "Buy eggs" --submit   # type into the focused text field (tap it first)
apvt key cmd+s tab esc     # keys as on a hardware keyboard: shortcuts, Tab, Esc, arrows
apvt tap 'text:Row 3' --modifiers cmd   # ⌘-click (iOS: ⌘ held on the hardware keyboard)
apvt shake                 # iOS Simulator: Device › Shake, and which motionEnded overrides got it
apvt crash                 # why the app crashed: cause, file:line, what came just before
apvt perf                  # SwiftUI bodies evaluated too often or too slowly, and late frames
apvt flow flows/checkout.yml    # run the launch / tap / type / check steps in a file: ✓ / ✗ per step
apvt launch-env            # env vars that make an Xcode-launched app load the agent
apvt status                # simulators, and the apps (simulator and macOS) that have the agent
apvt guide                 # the long help: every command and how they fit together
apvt skill --install       # write .claude/skills/apvt/SKILL.md for Claude Code
```

### The fix loop

```bash
apvt inspect --source . --save before.json   # issues, each with the source lines to change
# edit the code
apvt run && apvt tap text:Checkout           # rebuild, relaunch, go back to the screen
apvt verify --baseline before.json --source .
```

`--source <dir>` (or `$APVT_SOURCE`) searches the app's `.swift` files and prints, under each
issue, the lines likely to cause it: the SwiftUI modifiers near the view's identifier or text
(`.frame(width: 170)`, `.fixedSize()`, `.offset(...)`), or a UIKit / AppKit view's fixed
constraints, `numberOfLines`, `clipsToBounds`. They are guesses from the text of the code:

```
E truncated: @77 Text #delivery-date "Arrives Tuesday, December 8 – Thursday,…" (42.7,481 164x15.7) needs 336pt on one line but has 164pt: about 49% of it is shown
    src Sources/CheckoutView.swift:94  .frame(width: 170, alignment: .leading)  — .frame on @77 Text #delivery-date "Arrives Tuesday, December 8 – Thursday,…"
    src Sources/CheckoutView.swift:95  .accessibilityIdentifier("delivery-date")  — identifier "delivery-date"
```

`apvt verify` compares the screen now with a snapshot saved by `inspect --save`: which issues
were fixed, which are still there, which are new, and how the nodes of the old issues changed
size. `@N` numbers change between snapshots, so issues are matched by the node's type,
identifier and text. It exits 1 while errors remain (`--fail-on`), like `inspect`.

```
fixed 35, still there 0, new 0
✓ fixed wider-than-screen ×1: @14 .frame
✓ fixed offscreen ×27: @21 RoundedRectangle, @34 Text "$34.50", @36 Button, …
✓ fixed truncated ×2: @77 Text #delivery-date "Arrives Tuesday, December 8 – Thursday,…", …
nodes of the old issues now (5 resized, 12 only moved):
  @33 Text "$34.50" (401,132 13.7x98) → (335.7,132 50.3x18)
  …
result: no issues left
```

### Network and logs

The agent records the app's HTTP requests from launch (URLSession and NSURLConnection; not
background sessions or WebSockets) and can answer or change them, like a debugging proxy but
with no proxy, certificate or code in the app:

```bash
apvt net                                  # #id method status time size url, failures first in the header
apvt net show 2                           # headers (tokens shortened; --reveal) and bodies, JSON pretty-printed
apvt net rewrite feed.json --set 'items[0].title="An extraordinarily long product title"'
apvt net mock profile.json --json '{"name":"Maximilian Alexander von Hohenzollern"}'
apvt net mock feed.json --status 503 --delay 500
apvt net fail profile.json --error offline --times 1
apvt net rules; apvt net remove           # rules last, across relaunches, until removed
apvt logs --level error --since 30s       # os_log / Logger / NSLog (the app's own) and print / stderr
apvt net save run.har                     # requests and responses as a HAR file
apvt net replay run.har --strict          # answer from it (or from a Proxyman / browser HAR); fail the rest
```

```
APVTSample (dev.apvt.sample, pid 79595): 2 requests since launch · 1 rule active
#1    GET    200 21ms 48B  http://localhost:18765/profile.json
#2    GET    200 13ms 221B  http://localhost:18765/feed.json  [rule 2: rewrite]
```

A URL pattern is a substring of the URL, a pattern with `*`, or `re:<regex>`. `--set` edits the
JSON body: `path=value`, `items[*].price=0`, `items+={"id":4}`, `-user.avatar`. A rule applies to
requests made after it, so make the app send the request again (refresh, navigate, or
`apvt launch`), then `apvt inspect`: long texts, empty lists and server errors can be tried on
the real screen without a backend. `inspect` notes failed requests, active rules and errors
the app logged. `APVT_NET=0` / `APVT_LOGS=0` in the app's environment keep the agent out of its
network / its stdout and stderr.

`apvt net replay` turns each saved response into a mock rule for its method and exact URL; a URL
saved several times answers in the saved order, then keeps the last answer. Binary bodies and
bodies over 256 KB are left to the network. `--only <pattern>` replays part of a file,
`--timing` keeps how long each answer took, `--replace` removes the rules there were.

### Building, tapping, waiting

`apvt run` finds the `.xcworkspace` or `.xcodeproj` in the current folder, its app scheme
(`--scheme` when there are several) and the destination (the booted simulator, or this Mac),
builds with `xcodebuild -quiet` in Xcode's DerivedData, then `apvt launch`es the built app. A
failed build prints its `error:` lines with paths relative to the folder, not the log.

`apvt tap <selector>` taps the middle of the node's visible part. iOS: a UITouch with its
IOHIDEvent sent through `UIApplication.sendEvent` (UIKit controls, list rows; a text field is given the focus), and
SwiftUI buttons, toggles and links pressed through accessibility, as VoiceOver
presses them (a synthesized touch does not reach SwiftUI's gesture containers). A view with an
`.onTapGesture` gets a touch event where UIKit takes the hardware's, which its gesture does see
(not with `--modifiers` or `--fallback`: the tap then warns that it most likely did not run). macOS:
mouse down and up posted to the app's own event queue; the app may be in the background and
stays there. No Accessibility permission and no simulator
window are needed. It then waits until the screen settles and says when another view took the
tap (an overlap). `--fallback` uses public API only.

Which node: a selector matches the app's own views. An `#identifier` the app set reaches into
system chrome when nothing of the app's has it (a toolbar button: `apvt tap '#add'`), and
`--include-system` matches system and private views for any selector. Nodes that are hidden
(a List cell kept for reuse after its row went) are passed over when visible ones match, so
`--index 1` is the first on screen. A text SwiftUI did not lay out (a segmented Picker's
option, 0x0) is tapped on the native view that draws it (its `UISegment`).

`--modifiers cmd,shift` (also `option`/`alt`, `ctrl`; `⌘⇧`) holds modifier keys during the
tap: macOS mouse events carry the flags, flagsChanged events surround them and
`NSEvent.modifierFlags` reports them while the app handles the click, so ⌘-click adds to an
`NSTableView` / SwiftUI `List` selection, ⇧-click extends it, and
`TapGesture().modifiers(.command)` fires. iOS: the keys go down on UIKit's hardware keyboard
before the touch and up after it, so `UIEvent.modifierFlags` and
`UIGestureRecognizer.modifierFlags` see them (SwiftUI's gesture modifiers are macOS-only).
`--double` taps twice (iOS: UIKit's double-tap recognizers see it; SwiftUI's
`onTapGesture(count: 2)` outside a list does not see synthesized touches). `--right`
right-clicks (macOS): a context menu opens as window 1, whose items `apvt tap text:Rename
--window 1` picks, and `apvt key esc` closes. A tap that opens a
menu (macOS) says so, with the window's number and the items. Modifiers, `--double` and `--right` always
synthesize the touch or click (never accessibility).

A toggle, a switch (UISwitch, NSSwitch, a checkbox) or a row holding one switch is tapped on the
switch, not in the middle of its label (which does not flip it), and the tap says what changed:
`switch @30 Switch: off → on`, or a warning when it is still the same. On iOS the switch gets a
touch and, if that does not flip it, accessibility activation and then its own `setOn`.

`--settle` (any command that reads the screen) takes snapshots until two in a row have the same
layout and no request is running, up to 5 s after the first; when the screen does not settle, it says which
nodes kept changing.

### Flows

A screen that takes a launch, three taps and some typing to reach is reached again after every
fix. Write the steps once, one apvt command per line, and run them with `apvt flow`:

```yaml
# flows/settings.yml
app: dev.apvt.sample          # added as --app to each step (launch: as the app)
device: iPhone 17 Pro         # optional; platform: macos for a Mac app
steps:
  - launch -- -screen settings
  - tap type:TextField
  - type "${NAME:-Ada Lovelace}" --replace
  - assert 'text="Save changes"' --visible --inside screen
  - inspect
```

```
$ apvt flow flows/settings.yml
flow flows/settings.yml: 5 steps on dev.apvt.sample
✓ 1 launch -- -screen settings  (3.5s)  launched APVTSample (dev.apvt.sample, pid 41007) · bench-apvt; its agent answers
✓ 2 tap type:TextField  (11.3s)  tapped @108 TextField at (201,374.5) by giving it the keyboard focus (under it: UIKitTextField)
✓ 3 type "Ada Lovelace" --replace  (0.6s)  typed into UIKitTextField placeholder:"Display name" of APVTSample (dev.apvt.sample, pid 41007)
✓ 4 assert 'text="Save changes"' --visible --inside screen  (0.7s)  PASS @152 Text "Save changes": visible — (36,416.7 106x20.3) on screen
✓ 5 inspect  (0.7s)  no issues found (210 nodes checked)
all 5 steps passed
```

A step is any of `run`, `launch`, `tap`, `key`, `shake`, `type`, `inspect`, `verify`, `assert`, `query`,
`tree`, `screenshot`, `net …`, `logs`, `crash`, `status`, or `wait <seconds>`. The flow's
`app`, `device` and `platform` are added where the command takes them and the step does not
give its own. Quote selectors that start with `#` (YAML comments). `${NAME}` comes from
`--var NAME=value` or the environment, `${NAME:-text}` has a default. Steps run in the file's
folder, so a `--baseline` or `--project` next to the flow is found from anywhere.

A failed check (inspect finds an error, an assert or verify fails) is marked ✗ and the flow
goes on; a step that cannot run (a selector that matches nothing, an app that crashed) is
marked `!`, stops the flow and prints its output. Exit 0: all passed, 1: a check failed, 3:
stopped. `--from N` / `--until N` run part of it, `--verbose` prints every step's output,
`--json` gives each step's arguments, exit code and output. Examples:
`Examples/APVTSample/flows/`, `Examples/APVTMacSample/flows/`.

On iOS, `apvt tap` on a text field gives it the keyboard focus directly: in an app that has not
shown the keyboard yet, a synthesized touch blocked it for about 15 s and left no field
focused (iOS 27.2 simulator).

### Crashes and hangs

The agent keeps a flight file per run in `/tmp/apvt-<uid>/`: what the app printed, each
request, and each time the main thread did not answer for a second or more (with the app's
function it was in: `apvt logs --level hang`, and a note in `inspect`). On a crash, signal
handlers and the uncaught-exception handler add what killed it and the crashed thread, then
let the crash go on (the handlers before them run, and the system writes its report).

```
$ apvt tap '#crash-swift'
error: APVTSample (dev.apvt.sample, pid 7113) crashed after the tap
why: Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range (SIGTRAP)
$ apvt crash
APVTSample (dev.apvt.sample, pid 7113) crashed 2s ago, 12.4s after it started
cause: Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range (SIGTRAP) · EXC_BREAKPOINT
where: APVTSample.debug.dylib`closure #2 in closure #1 in TroubleScreen.body.getter + 356 (TroubleScreen.swift:15)
the main thread (com.apple.main-thread), the app's frames marked ▸:
  …
just before (seconds since start):
  +9.588s HANG main thread blocked 1610ms in APVTSample.debug.dylib`TroubleScreen.freeze() + 52
  +12.382s out about to read item 5
  +12.382s err Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range
```

`apvt crash` reads the system's crash report (`~/Library/Logs/DiagnosticReports`, simulator
apps included) for the symbolicated frames and file:line. A command that finds the app gone
says it crashed, and `apvt status` lists crashes of the last hour. On macOS, AppKit catches an
exception raised in an action and lets the app go on: it is logged as an error line.
`APVT_CRASH=0` leaves signals and exceptions alone; `APVT_HANG_MS` changes the hang threshold.

### Performance

`apvt perf` measures a window of the running app: how often each SwiftUI view type's body was
evaluated and how long it took (from SwiftUI's own AttributeGraph profiler), and the interval
before each frame. The host adds it up per view type and says what looks wrong:

```text
$ apvt perf                          # the next 3 s (--for 10); or: apvt perf -- apvt tap '#refresh'
perf: APVTMacSample (dev.apvt.macsample, pid 70732), 3.3s
frames: 190, every 16.7 ms (60 Hz), 3 slow (over 33 ms), worst 50 ms at +1.83s
bodies: 464 evaluations, 112 ms (all SwiftUI updates: 3307, 146 ms)
  updates  inst  ms/upd  total ms  same  view
      300    20    0.01       2.1  100%  ModelRow [index 0–19]
       31     1    0.05       1.7    0%  CounterLabel
       15     1    0.10       1.5    0%  PerfScreen
        3     1    34.7       104    0%  SlowSummary
        3     1    0.09      0.27    0%  SlowHost
  … 9 SwiftUI types, 112 updates (--all)
findings:
  slow-body SlowSummary: body takes 35 ms per evaluation (3×, 104 ms in all), more than a frame at 60 Hz
    fix: move the work out of body (sorting, formatting, decoding, images): do it once in the model or a .task and keep the result in state; body should only build views
  over-invalidation ModelRow: all 20 instances evaluated 300× with the same result 100% of the time: likely invalidated by state they do not show
    fix: pass ModelRow the values it shows instead of a whole ObservableObject, or make the model @Observable so a view updates only for the properties it reads; or split the state
  slow-frames 3 slow frames (over 33 ms, worst 50 ms) at +0.76s +1.83s +2.88s; SlowSummary's body (35 ms × 3) is the likely cause
```

`apvt perf -- <command>` measures while the command runs and 0.5 s after (`apvt …` runs this
apvt: a tap, a flow); `apvt perf start` … `apvt perf stop` measures around anything.
`--top N` rows, `--all` adds SwiftUI's own types, `--json` the aggregated report, `--save f.json`
the measurement (type names and counts only; `apvt perf report f.json` prints it again). Only types defined in the app bundle are listed
and judged. `same` is the share of evaluations whose result did not change: exact on macOS,
approximate in the simulator, so over-invalidation is a hint to check, not a verdict. Frames
delayed while apvt itself read the screen (`--settle`, `inspect`) are left out.
AttributeGraph is private API: on an OS without `AGGraphStartProfiling` and
`AGGraphArchiveJSON`, `apvt perf` says it cannot measure. More in [docs/perf.md](docs/perf.md).

### Launching

`apvt launch` terminates a running instance first, so the app always starts with the current
agent, and waits until the agent answers (`--wait`, 15 s by default). Arguments after `--` go to
the app: `apvt launch MyApp.app -- -screen profile`.

### iOS Simulator

`apvt launch` runs `apvt setup` on the simulator when it has not been (once per simulator boot),
installs the `.app` when given one, and launches it. After `apvt setup`, apps launched with
`xcrun simctl launch` or from the home screen have the agent too (not Xcode's Run: see below).
`apvt teardown` undoes it.

### macOS

`apvt launch path/to/MyApp.app` takes a built, native AppKit or SwiftUI app (a Debug build as
Xcode makes it; not Catalyst). There is nothing to set up beforehand.

- **One window at a time**: the key window (a sheet while one is up), or `--window <number|title>`;
  the header lists the others. Frames are points from the window's top-left corner, title bar
  included, and `offscreen` / `wider-than-screen` measure against the window. Screenshots are of
  that window.
- **Code signing**: with the Hardened Runtime, the app only loads libraries of its own team, so
  apvt signs its agent with the certificate of the app's team from your keychain (`--identity`
  picks another). An app that can never load the agent — Hardened Runtime without
  `get-task-allow`, a release build — is not launched; the error says how to build one that
  can. apvt never re-signs your app.
- **App Sandbox**: supported. apvt gives the app a sandbox extension for `/tmp/apvt-<uid>/`, and
  the agent answers over pipes there instead of a socket.
- `unsafe-area` and `small-target` are off (`--rule` turns one on); `apvt rules --platform macos`
  shows the wording used on the Mac.

With an agent in a simulator app and in a macOS app at once, name one: `--app <bundle-id>` or
`--platform ios-simulator|macos`.

### Apps launched by Xcode (Run, Xcode MCP)

In the simulator, Xcode replaces launchd's `DYLD_INSERT_LIBRARIES`, so an app it launches has no
agent. Give that launch the variables `apvt launch-env` prints instead — for example as the `environmentVariables`
of Xcode MCP's `DeviceInteractionInstallAndRun` (`apvt launch-env --xcode` adds
`"$(inherited)": ""` to keep the scheme's own; `--compact` prints it on one line for a shell wrapper), or in the scheme's Run > Environment Variables. The app then runs under Xcode, with its
console and `GetConsoleOutput`, and answers apvt.

For a macOS app, `apvt launch-env path/to/MyApp.app` prints the variables for that app (the
agent signed as the app needs it and, for a sandboxed app, a sandbox extension token that is
valid until the Mac restarts). Put them into the scheme's Run > Environment Variables: Xcode
MCP's `RunProject` takes no environment. `--shell` prints quoted `KEY=value` lines.

### Typing

`apvt type <text>` inserts text into whatever has keyboard focus, through `UIKeyInput` (macOS:
`NSTextInputClient`) as the keyboard does, so SwiftUI bindings, delegates and `.onChange` observe it. `--replace` clears the
field first; `--submit` presses Return (`textFieldShouldReturn`, `.onSubmit`). Tools that drive
the simulator by taps (Xcode MCP's `DeviceInteractionSynthesize`) can then tap the field and let
apvt type, instead of tapping keys one by one.

### Keys

`apvt key <key>...` presses keys in order, as on a hardware keyboard: `cmd+s`, `shift+tab`,
`esc`, `return`, `delete`, `forward-delete`, `up` `down` `left` `right`, `home`, `end`,
`page-up`, `page-down`, `space`, `f1`…`f12`, any US-keyboard character (`a`, `/`, `Z` =
`shift+z`, `?` = `shift+/`), with `cmd` (`command`, `⌘`), `shift`, `option` (`alt`), `ctrl`.
Each key prints where it went and what has focus after it, then the screen settles as after a
tap:

```
$ apvt key cmd+shift+k tab
pressed ⇧⌘K (cmd+shift+k) → menu item "Clear Counters" (Keys) with a key event · value: ""
pressed ⇥ (tab) → AppKitTextField #keys-name placeholder:"Name" with a key event · focus now: AppKitTextField #keys-email placeholder:"Email"
the screen settled 0.6s later · next: apvt inspect · apvt tree
```

macOS: key down and up (and flagsChanged for the modifiers) posted to the app's own queue,
with the key code, characters and flags a US keyboard gives: menu key equivalents, SwiftUI
`.keyboardShortcut` and `.onKeyPress`, `keyDown`, the field editor's bindings (Tab, arrows,
⌘A) and an open menu's tracking all react. The receiver is the menu item when one has the
key, else "the window's shortcuts … else" the focused view.

iOS: each key is an event of UIKit's own hardware keyboard (`UIPhysicalKeyboardEvent` from an
IOKit keyboard event, `handleKeyUIEvent:`) plus its presses (`UIPress`, to the focused
responder): `UIKeyCommand` and SwiftUI `.keyboardShortcut` (the receiver names the command),
`pressesBegan`, `.onKeyPress`, Tab between fields, arrows in a text field. In a focused text
field, characters, space, delete and return are made as the edits they stand for
(`UIKeyInput`; method `text input`): the keyboard's input queue applies synthesized ones late
and out of order. `--direct` runs the matching key command (or text edit) without an event.
The first key after a launch can take 5–15 s while UIKit sets up the hardware keyboard.
A key that an `.onKeyPress` handler takes still reaches the key-event path too (iOS gives the
agent no way to see that the press was handled), so a text field may also move its caret.

### Shake (iOS Simulator)

`apvt shake` does what Simulator's Device › Shake does (`simctl notify_post <udid>
com.apple.UIKit.SimulatorShake`): UIKit in the app makes a shake motion event for the key
window's first responder, and the event goes up the responder chain. Before it, the agent finds
that chain and the responders on it whose class overrides `motionBegan` / `motionEnded`, and
watches those methods (each call is recorded and then runs unchanged; nothing is watched before
the first `apvt shake`). It prints where the shake went and which of the app's overrides got it,
then the screen settles as after a tap:

```
$ apvt shake
shook the simulator (Device › Shake) → ShakeCounterController (the key window's first responder)
got it: ShakeCounterController — motionEnded (its own override, in APVTSample.debug.dylib)
got it: UIWindow — motionEnded (its own override, in APVTSample.debug.dylib)
UIKit got it too: UIApplication motionBegan, motionEnded
the screen settled 0.4s later · next: apvt inspect · apvt tree
```

When nothing of the app's got it, a `warning:` line names the chain it went up (an override on a
view controller that is not first responder never sees a shake). `--direct` sends the shake
from inside the app instead: UIKit's motion event, set to a shake, given to the first
responder's `motionBegan` and then `motionEnded`. (KIF's `_sendMotionBegan:` is gone from
UIApplication in iOS 27.) Not reached either way: shake detection from CoreMotion's
accelerometer, since the simulator has no sensor data. A Mac has no shake; `apvt shake` on a
macOS app is a usage error.

Every command takes `--json`, `--device <name|udid>`, `--app <bundle-id>`, `--platform` and
`--wait <seconds>` (wait for an app launched some other way); `inspect` and `tree` take `--save file.json`, and any command can
read it back with `--snapshot file.json`. Without `--app`, apvt picks the one app whose agent
answers — in a simulator only the foreground app does, iOS suspends the others. `inspect` exits 1 when it finds
an error (`--fail-on warning|never` to change). What is meant to be there, such as a title that
may end in "…", is left out with `--ignore 'truncated:#title'` (a rule and a selector, repeatable;
also for `verify`), and a note says so. Errors say what happened, why, and the command
that fixes it.

### What `inspect` checks

| rule | finds |
|---|---|
| `offscreen` | content cut off by, or beyond, the screen edge — the window's on macOS; inside a vertical scroll view only the left and right edges count. Four or more under one too-wide container are printed as one line (`--rule offscreen` lists each) |
| `wider-than-screen` | a container wider than the screen (macOS: the window), with the fixed-size children that pushed it; also content inside a vertical `ScrollView` pushed wider than it (not a horizontal scroll view's content) |
| `clipped` | content hidden by an ancestor that clips (`clipsToBounds`, `.clipped()`) |
| `truncated` | text that needs more room than its frame (measured with its font) |
| `squeezed` | text narrower than its longest word, controls collapsed to zero |
| `overlap` | texts / controls drawn on top of each other; an error when a text crosses a control's edge, a warning when it sits wholly inside one (a badge may be meant) |
| `unsafe-area` | text / controls under the status bar, Dynamic Island or home indicator (iOS) |
| `small-target` | controls smaller than 24x24pt (off on macOS unless `--rule small-target`) |
| `lone-divider` | a SwiftUI `Divider()` alone in an `HStack`: a 10pt vertical hairline where a horizontal rule was meant |
| `ambiguous-layout` | UIKit / AppKit views whose Auto Layout frame is ambiguous |
| `broken-constraint` | `Unable to simultaneously satisfy constraints`, with the conflicting set |

Contrast is not checked.

## How it works

- **Injection, macOS.** `apvt launch` opens the app with the agent in `DYLD_INSERT_LIBRARIES`
  (`open -n … --env`), signed for the app's team when its code signature asks for that.
- **Injection, iOS Simulator.** `apvt setup` sets `DYLD_INSERT_LIBRARIES` in the simulator's launchd to a tiny
  loader; in user-installed apps only, the loader `dlopen`s the agent. Apps launched with
  `xcrun simctl launch` or from the home screen get it. **Xcode's Run does not**: it passes its
  own `DYLD_INSERT_LIBRARIES` (Main Thread Checker), which replaces launchd's, and loading the agent
  through Xcode's debugger did not work (see the docs). Build/run with Xcode, then relaunch with
  `xcrun simctl launch <udid> <bundle-id>` — or pass `apvt launch-env`'s variables to Xcode's
  launch, which puts the agent itself into `DYLD_INSERT_LIBRARIES`.
- **SwiftUI.** The agent sets `SWIFTUI_VIEW_DEBUG` before SwiftUI builds its first view graph and
  reads each hosting view's `makeViewDebugData()`: SwiftUI's own layout (types, frames,
  modifiers, texts). ScrollView content is mapped through the UIScrollView SwiftUI made for it.
  That data is sometimes an error for the whole hosting view; the agent then reads the tree
  unserialized, inside SwiftUI's update lock, and serializes it in parts.
- **Network and logs.** A URLProtocol, registered and put first in the `protocolClasses` of
  every `URLSessionConfiguration.default` / `.ephemeral` (the agent loads before the app's
  `main`), records each request and sends it on with a session of its own, applying rules on the
  way. Logs come from `OSLogStore(scope: .currentProcessIdentifier)` and from a pipe the agent
  puts in front of stdout and stderr, passing every byte on.
- **Crashes and hangs.** `sigaction` handlers (on an alternate stack) write with `write(2)` and
  `backtrace_symbols_fd` only; a watchdog thread pings the main queue and, when it does not
  answer, suspends the main thread for a moment to walk its frame pointers. Time the agent
  itself spends on the main thread (snapshots) is not counted as a hang.
- **Performance.** `apvt perf` calls AttributeGraph's `AGGraphResetProfile`,
  `AGGraphStartProfiling` and `AGGraphStopProfiling` (looked up with `dlsym`), then
  `AGGraphArchiveJSON`, reads the body nodes' counts from the archive in the app's tmp folder
  and deletes it (it holds the app's data). A display link on the main run loop times frames.
  Nothing is loaded or running until the first `apvt perf`.
- **Agent ↔ host.** A unix socket under `/tmp/apvt-<uid>/` (the simulator shares the host's
  filesystem); named pipes there for a sandboxed macOS app. The agent collects; the host judges.
- **Platforms.** `Platform` (`Sources/APVTCore/Platform/Platform.swift`) is the seam: injection,
  discovery and screenshots per platform; analysis, selectors, assertions and output are shared.
  The snapshot model (`Sources/APVTModel`) has nothing iOS-specific.

Measurements behind these choices: [docs/ios-simulator.md](docs/ios-simulator.md),
[docs/macos.md](docs/macos.md), [docs/perf.md](docs/perf.md).

## Layout

```
Sources/APVTModel/   snapshot model, wire protocol, SwiftUI debug-data parser (host + agent)
Sources/APVTCore/    host: platforms, agent build, analysis, selectors, assertions, output,
                     xcodebuild (Build.swift), HAR, crash reports, perf aggregation
Sources/apvt/        command line
Agent/Shared/        in-app agent: entry point, server, network, logs, crashes and hangs, perf (every platform)
Agent/iOS/           in-app agent, UIKit side: collection, typing, taps (built for the simulator by the host)
Agent/macOS/         in-app agent, AppKit side (built for macOS by the host)
Agent/Loader/        launchd loader (iOS Simulator)
Plugins/, Tools/     embed Agent/ + APVTModel sources into the apvt binary
Examples/APVTSample/ sample iOS app with planted layout mistakes (and clean screens)
Examples/APVTMacSample/ the same for macOS
Examples/api/         the JSON the samples' network screen loads (python3 -m http.server 18765)
Tests/APVTCoreTests/ tests on snapshots recorded from the sample app
```
