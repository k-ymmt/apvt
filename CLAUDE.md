# apvt

A command line that shows an AI agent what the views of an iOS Simulator app or a macOS app look
like (issues, view tree, frames, annotated screenshots) with no code in the app. See README.md
for usage, and docs/ios-simulator.md and docs/macos.md for the measurements behind the design.

## Build and test

```bash
swift build
swift test          # includes building the agent for the simulator and for macOS (needs Xcode)
```

`Agent/` is not compiled by `swift build`: the `EmbedAgentSources` plugin embeds `Agent/**` and
`Sources/APVTModel` into the binary, and apvt compiles them at run time with `xcrun --sdk
iphonesimulator|macosx swiftc` (`apvt setup` / `apvt launch`, or the
`agentAndLoaderBuildForTheSimulator` and `theAgentBuildsForMacOS` tests). `Agent/Shared` goes
into both agents, `Agent/iOS` and `Agent/macOS` into one each. After changing agent code:
`swift build && .build/debug/apvt launch <app>` (rebuilds the agent and restarts the app with it).

## Verifying against the simulator

```bash
cd Examples/APVTSample && xcodegen generate   # project.yml is the source of the .xcodeproj
xcodebuild -project APVTSample.xcodeproj -scheme APVTSample -destination 'id=<udid>' -derivedDataPath <dir> build
xcrun simctl install booted <dir>/Build/Products/Debug-iphonesimulator/APVTSample.app
apvt setup && xcrun simctl launch booted dev.apvt.sample -screen profile && apvt inspect
```

Screens: profile, pricing, badge, header, form, divider, uikit (planted defects), settings, feed (clean:
must report nothing), network (clean once loaded; serve `Examples/api` with
`python3 -m http.server 18765` and try `apvt net` / `apvt logs` on it), trouble (hangs and
crashes on purpose: `apvt tap '#crash-swift'` then `apvt crash`), perf (`apvt perf` must report
slow-body SlowSummary, over-invalidation ModelRow and slow-frames; the fixtures `perf-*.json`
are re-recorded as `PerfTests.swift` says), keys (not a fixture: `apvt key` and `apvt tap
--modifiers/--double`; `flows/keys.yml` must pass, on an iPad simulator), shake (not a fixture:
`apvt shake` and `--direct`; `flows/shake.yml` must pass). After changing collection or analysis, re-record the fixtures as described
in `Tests/APVTCoreTests/Support.swift` and keep `AnalyzerTests.expected` exact.

## Verifying against a macOS app

```bash
cd Examples/APVTMacSample && xcodegen generate
xcodebuild -project APVTMacSample.xcodeproj -scheme APVTMacSample -derivedDataPath <dir> build
apvt launch <dir>/Build/Products/Debug/APVTMacSample.app -- -screen profile && apvt inspect
```

Screens: profile, pricing, badge, header, form, divider, appkit (planted defects), settings, feed, network (clean),
trouble, perf, keys (`flows/keys.yml` must pass). `apvt run` in the sample's folder builds and launches it in one step.
The fixtures are `mac-sample-<screen>.json`, the exact results `AnalyzerTests.macExpected`.
`SwiftUIDebugParser` and the analyzer are shared: after changing either, check both samples.

## Rules of the code

- The agent collects; the host judges. Verdicts, selectors and wording live in `APVTCore`.
- `APVTModel` is Foundation-only and compiles for both the host and the agent; agent files never
  `import APVTModel` (they are compiled into one module with it).
- Swift only. Private API through `NSSelectorFromString` / runtime calls; no Objective-C files.
- Output is for agents: one line per finding, `@N` node numbers, frames as `(x,y wxh)` in points,
  errors as `error:` / `why:` / `fix:` with runnable commands.
- Crash and hang capture is `Agent/Shared/CrashMonitor.swift` (the flight file); reading it and
  the system's crash report is `Sources/APVTCore/Crash.swift`. Signal handlers write with
  `write(2)` only. Taps are `Agent/*/Tapper.swift`; on iOS a SwiftUI control is
  pressed through accessibility (decided on the host: `Session.pressedThroughAccessibility`; a
  tap gesture gets a HID event, `HID.tap`, decided by `Session.reachesTapGesture`; a touch that
  SwiftUI will not see is said by `Session.unreachedNote`).
- Keys: names and codes (macOS key codes, HID usages, characters) are `APVTModel/Keys.swift`,
  tested on the host; delivery is `Agent/*/Keyboard.swift`. macOS posts key / flagsChanged
  events and answers `NSEvent.modifierFlags` while a modified click is handled; iOS drives
  UIKit's hardware keyboard (`UIPhysicalKeyboardEvent` + `UIPress`), and makes text keys in a
  focused field through `UIKeyInput` (docs/ios-simulator.md says why).
- Shake (iOS only): the host posts the simulator's shake (`simctl notify_post`,
  `IOSSimulatorPlatform.shakeDevice`); `Agent/iOS/Shaker.swift` only watches the motion
  overrides on the first responder's chain (and sends the shake itself for `--direct`); which
  calls are the app's and the wording are `Sources/APVTCore/Output/ShakeText.swift`.
- Text fonts: what SwiftUI resolved for a Text (font, line limit, line height) is read from its
  debug data by `ResolvedText` in `APVTModel/SwiftUIDebugParser.swift`. A text laid out with
  TextKit 2 (`.lineHeight(…)`, a selectable one) has only its text storage's address there:
  `Agent/Shared/TextStorage.swift` reads that storage, hands the parser the font's name and
  size and the paragraph style, and keeps the font for `Agent/*/TextMeasure.swift`. The `feed`
  screens of both samples plant such texts and must report nothing.
- Network and log capture live in `Agent/Shared` (`NetworkMonitor`, `LogMonitor`); rules and
  their JSON edits in `APVTModel` (`Network.swift`, `JSONEdit.swift`), so the host can test them.
  Nothing on the snapshot path may query the log store synchronously (about 1 s per query).
- `apvt flow` (`Sources/APVTCore/Flow.swift`) runs each step as its own apvt process in the
  flow file's folder; it only parses, adds `--app`/`--device`/`--platform`, and summarizes.
  Example flows in `Examples/*/flows/` are parsed by `FlowTests`; run them after changing taps.
- `apvt perf`: the agent (`Agent/Shared/PerfMonitor.swift`, frame clocks in `Agent/*/PerfPlatform.swift`)
  drives AttributeGraph's profiler through dlsym and sends type names and counts only (archive
  node values are app data); aggregation and findings are `Sources/APVTCore/Perf.swift`.
  Nothing perf-related may run before the first `perf` request. See docs/perf.md.
- New platforms implement `Platform`; nothing above it may assume iOS. Rules that differ per
  platform (off by default, wording) are decided in `Analyzer(for:)` / `Rule`, not in the agent.
