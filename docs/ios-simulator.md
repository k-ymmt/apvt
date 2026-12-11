# iOS Simulator: what was measured, and what it decided

Measured on Xcode 27.1 beta, macOS 27, iPhone 17 Pro simulator, iOS 27.0 (2026-10-06/07).
Reference: vlmkit's iOS Simulator work (`docs/ios-simulator.md` there) used launch-time
injection and an Objective-C agent; apvt keeps the injection idea and measures the rest again.

## Getting into the app

| candidate | measured | decision |
|---|---|---|
| `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES` + `simctl launch` | loads into any app, Apple's included | works, but only for launches apvt makes |
| `simctl spawn <udid> launchctl setenv DYLD_INSERT_LIBRARIES` | every process launched afterwards loads it (apps and daemons) | **`apvt setup`**, with a loader that acts only in user apps |
| a per-launch `DYLD_INSERT_LIBRARIES` (what Xcode's Main Thread Checker passes) | replaces launchd's value: the loader is not loaded | Xcode Run needs another way |
| `lldb` attach + `expr dlopen(...)` on a running Debug build | works (3–11 s); refused while Xcode's debugger is attached | used inside Xcode instead: |
| auto-continuing `UIApplicationMain` breakpoint that `dlopen`s, set before the target exists (as an init file is) | loads the agent under a debugger with the Main Thread Checker injected; SwiftUI debug data complete | **`apvt setup --xcode`** |

LLDB breakpoint names may not contain `-` (`apvt_agent`, not `apvt-agent`).

**Which init file Xcode reads.** The first real Xcode Run did not load the agent with the hook in
`~/.lldbinit-Xcode`. LLDB sources `~/.lldbinit-<program>` when it exists, else `~/.lldbinit`;
Xcode itself has no init-file code (no `lldbinit` string in its plug-ins), and Xcode 27 debugs
from `lldb-rpc-server`. Measured with copies of Xcode's `lldb` under a temporary HOME holding
every candidate file: a copy named `Xcode` reads `.lldbinit-Xcode`, `lldb` reads `.lldbinit-lldb`,
and `lldb-rpc-server` reads `.lldbinit` (not `.lldbinit-lldb-rpc-server`). With the hook in that
`.lldbinit`, the `lldb-rpc-server` copy attached to a wait-for-debugger launch carrying the Main
Thread Checker loaded the agent (`loaded by xcode`) and `apvt inspect` answered. So the hook lives
in `~/.lldbinit`; `apvt setup --xcode` moves an older `~/.lldbinit-Xcode` block there.

**The second real Xcode Run** read `~/.lldbinit` (the breakpoint fired) but stopped the app at
`UIApplicationMain` instead of continuing, with the breakpoint twice (`breakpoint 1.1 2.1`): Xcode
sources the init file more than once, and LLDB stops when a breakpoint's command fails, whatever
auto-continue says. The hook is now `command script import` of `apvt_lldb.py` (written next to the
agent): it creates the breakpoint once per debugger (by name, in the dummy target), evaluates
`setenv` / `dlopen` with explicit C expression options, skips non-simulator targets and apps the
launchd loader already reached, always returns False (never stops the app), and logs each hit to
`/tmp/apvt-<uid>/xcode-hook.log`. Measured with the `lldb-rpc-server` copy sourcing the init file
twice: one breakpoint, "agent loaded", the app running, `inspect` answering (iOS 26.5 too).
apvt reads `HOME` for the init file, as LLDB does (FileManager ignores it).

The loader (`Agent/Loader`) links only libSystem and the Swift runtime; daemons load it and
return. It checks `_NSGetExecutablePath` for `/data/Containers/Bundle/Application/` (image 0 is
the inserted library itself, not the executable).

## Swift only, no Objective-C

`@used @section("__DATA,__mod_init_func") let f: @convention(c) () -> Void = { … }` is a working
dylib constructor in Swift 6.4 (no experimental flag; the linker turns it into `__init_offsets`).
Private API is reached with `perform(NSSelectorFromString(…))`, swizzling with
`method_setImplementation` + `imp_implementationWithBlock`. The agent has no Objective-C.

## SwiftUI's own layout

`_UIHostingView` (and every hosting view subclass) answers `makeViewDebugData` with JSON: nodes
with properties by id — 0 type, 1 value, 2 transform, 3 position, 4 size — position and size
being the layout frame in the hosting view's coordinates.

- It is empty unless `SWIFTUI_VIEW_DEBUG` is set when the view graph is created. The value is a
  bit mask (`1` gives types only; `31` gives frames). Writing `_ViewDebug.properties` (a local
  symbol in SwiftUICore, reachable from LLDB) afterwards does **not** reach existing graphs,
  even after a relayout: the agent must be in before the first graph, hence launch-time loading.
- Cost: ~1–3 s and ~1 MB for a root hosting view, ~0.1–0.2 MB per screen; a snapshot of a
  sample screen takes 4–5 s end to end.
- Children are listed last-first. Most nodes are modifiers without a frame; apvt keeps the
  framed ones and folds the modifiers in as `[clipped, offset, frame(width: 150), …]`.
- A `Button` is the framed node above a `ButtonActionModifier`; a `Text` inside a collapsed
  button label has no frame of its own (kept as `textNotLaidOut` on the nearest framed node).
- `ScrollView` content is recorded in its own coordinate space, starting below a frameless
  `SystemScrollView` node. The UIScrollView SwiftUI creates for it (`HostingScrollView`) has the
  same content size and converts those coordinates to the screen.
- `.offset` leaves the layout frame where it was; descendants carry the moved frame.
- The whole debug data can be `{"error": …}`, as on macOS (docs/macos.md): with a NavigationLink
  outside a List in a NavigationStack, all of the stack's content. It is read the same way, in
  parts (`Agent/Shared/SwiftUIDebugData.swift`); nothing had to be rebuilt in the screens tried.
- The first read after a launch takes 5 to 6 s (type names), later ones under 1 s.
- Accessibility identifiers are not in the debug data. They come from the accessibility
  elements (`ApplicationAccessibilityEnabled` on the device, which `apvt setup` sets) matched by
  frame; an identifier set on a container reaches every element inside, so a group of elements
  with one identifier names their lowest common ancestor.
- Texts carry their `LocalizedStringKey`, not the shown string: the agent localizes with the
  app's bundles and puts interpolated arguments (`value(25, nil)`) back.
- Fonts are serialized only partly (a `.bold()` font loses its style; list section fonts are not
  there at all). Without a declared font the agent picks the text style under which the string,
  wrapped at the frame's width, is as tall as the frame; issues relying on a guessed font are
  warnings (`squeezed` stays an error when the word would not fit in the smallest text style
  either: no guess explains that).
- A Text with **`.lineHeight(…)`**, and a selectable one (`.textSelection(.enabled)`), is laid
  out with TextKit 2, and its debug data has no attributed string, only
  `"<NSTextContentStorage: 0x…>"` (the same as on macOS, see docs/macos.md). Guessed from the
  taller line, a body "7" with a 1.6 line height was taken for a 22pt font and reported
  `squeezed`. The agent reads that storage (`Agent/Shared/TextStorage.swift`): the font's name
  and size and the paragraph style's description go below the attribute for the parser, and
  the `UIFont` itself is kept and measured with, so these texts are not guessed
  (`.SFUI-Semibold`, `.SFUIMono-Regular`, `.SFUI-RegularItalic`, `Georgia`: all as drawn). The
  line height is read as on macOS: 17pt × 1.6 is 27.2pt a line. Texts SwiftUI lays out the
  other way have no storage, and are guessed as before.

- A ScrollView's accessibility elements hang off SwiftUI's UIKit containers under the hosting
  view (`PlatformContainer`, `HostingScrollView`), not off the hosting view: the agent visits
  those too, but not UIKit's navigation views, which announce elements of their own ("Toolbar").
- `.background(…).accessibilityIdentifier(…)`: the elements carrying the identifier are the
  content's; their common ancestor is climbed through modifier nodes whose other children are
  shapes, so the identifier names the decorated container (as the code reads).
- Words for `squeezed` are the system's word breaks (`enumerateSubstrings(.byWords)`):
  "Montgomery-Williamson" wraps at the hyphen and must not count as one word.

## Using it as an agent (measured with a subagent fixing the sample)

A Sonnet subagent, given only `apvt --help`, found and fixed the pricing and profile screens and
verified with `assert`. What it hit, and what changed:

- an app in the background is suspended and its agent never answers: a 2 s ping now picks the
  one answering app, and names the silent ones with the command that brings them forward;
- right after `simctl launch` the agent is not there yet: `--wait <seconds>` waits for it and for
  the first screen (1.5 s after start);
- `inspect` exited 0 with errors: it now exits 1 on errors by default;
- the hyphen false positive and the identifier on the inner VStack (both above).

## UIKit

- `-[UIView engine:willBreakConstraint:dueToMutuallyExclusiveConstraints:]` is called before every
  break; the agent wraps it and records the conflict. Conflicts inside UIKit's own views
  (alerts, the keyboard's prediction bar — seen in Laperm's "New Vault" alert) are marked
  `system` and left out of the issues.
- `hasAmbiguousLayout` per Auto Layout view.
- A sheet with a small detent (`.height(200)`) is drawn scaled, 386 of 402pt wide: frames are
  in screen points, its texts are laid out in the unscaled ones. A text carries that size
  (`layoutWidth`, `layoutHeight`) when it differs, and is judged by it.
- A control other than a button or text field is a leaf: a `UISwitch` holds a 630pt-wide image view.
- SwiftUI's List cells are private UIKit classes (`…ListCollectionViewCell`); being private hides
  their UIKit insides, not the SwiftUI content of their hosting views.
- A `NavigationSplitView` on an iPhone holds a private `…AdaptiveColumnSeparatorView` whose frame
  is ±`greatestFiniteMagnitude`: frames are never converted to `Int` unchecked (`Describe.number`
  prints `inf`).
- A sheet is in the window of the screen that presents it: each presentation is a
  `UITransitionView` right under the `UIWindow` (the presenting screen's is the first). `overlap`
  compares only nodes of one presentation. (A tab bar controller has a `UITransitionView` too,
  further down: it is not a presentation.)

## Taps on SwiftUI controls (iOS 27.2, iPhone 17 simulator)

- In a `List`, a synthesized touch selects the cell, which presses a button of the automatic
  style and opens a NavigationLink, but not a `.plain`, `.borderless` or `.bordered` button, nor
  two buttons in one row. All of those are pressed by `accessibilityActivate`. In the debug data
  only they are a `Button`; the automatic one is just its label.
- `.onTapGesture` (debug data: `AddGestureModifier<_EndedGesture<TapGesture>, …>`, trait
  `tapGesture`) is not reached by a UITouch handed to `sendEvent:`, in a list or outside, and
  offers no activation. The same IOKit digitizer event put into `UIApplication _enqueueHIDEvent:`
  reaches it, once `BKSHIDEventSetDigitizerInfo` (BackBoardServices) has addressed it to the
  window's `_contextId`: UIKit then does the hit test and makes the touch. It worked for
  `.onTapGesture` (count 2 too), `SpatialTapGesture` (its location is right), simultaneous and
  high-priority ones; in lists, scroll views, buttons, a scaled sheet and landscape. Buttons and
  UIKit controls took it too, but keep the way they are pressed. Modifier keys held on the
  hardware keyboard do not show in it, so a tap with `--modifiers` stays a UITouch.
- With `AccessibilityEnabled` and `ApplicationAccessibilityEnabled` (`com.apple.Accessibility`)
  both 0, SwiftUI offers no elements and nothing is pressed. `ApplicationAccessibilityEnabled` 1
  is enough, whatever the other one is; `apvt launch` sets it each time.
- The first keyboard of an app on a newly made simulator: a field given the focus has it, then
  `UIKeyboardWillShow` 0.6 s later, the main thread is blocked for about 6 s, and
  `-[_UIRemoteKeyboards queue_failedConnection:]` resigns the first responder (5 of 6 launches).
  Focus given again stays. The agent does so only for that loss, which it knows by the caller on
  the stack when editing ends (`Agent/iOS/FocusKeeper.swift`).

## Keys and modifier taps (iOS 27.2, iPad Pro 11-inch simulator)

- `UIApplication _enqueueHIDEvent:` and `handleKeyHIDEvent:` with an IOKit keyboard event did
  nothing visible: no key command ran (the event carries no target context).
- `_physicalKeyboardEventForWindow:` → `UIPhysicalKeyboardEvent _setHIDEvent:keyboard:` with the
  `GSKeyboard` from `_hardwareKeyboard:YES` → `handleKeyUIEvent:` works: the keyboard reads the
  layout and its modifier state into the event (⇧ down: `_modifierFlags` 131072, the B key
  then reads "B"), key commands run (SwiftUI `.keyboardShortcut("s")` counted), Tab moves focus
  between fields, arrows move the caret. Filling the event's inputs by hand without the
  `GSKeyboard` ran ⌘S but lost space and return.
- That path sends no presses: SwiftUI `.onKeyPress(.upArrow)` on a text field stayed silent.
  `_pressInfoForPhysicalKeyboardEvent:` + `UIPress _loadStateFromPressInfo:` +
  `setResponder:` (the first responder; without it nothing happens) + `_pressesEventForWindow:`
  `_addPress:forDelayedDelivery:` + `sendEvent:` reaches it. Presses alone do not fall back to
  key commands or Tab, so both are sent (key commands first: a matching command gets no press).
- Delivering a whole key in one main-queue turn left UIKit's keyboard work for after it: text
  arrived out of order. Each step is its own turn, 30 ms apart.
- Even then, in a focused text field a space landed after the next character and delete and
  return were lost (autocorrection off too). Characters, space, delete and return in a focused
  field are therefore made through `UIKeyInput` (presses still go first).
- The first key after a launch blocks the main thread 5–15 s (UIKit sets up the hardware
  keyboard); later keys take milliseconds.
- Modifier keys held down this way before a synthesized touch show up in the touch's
  `UIEvent.modifierFlags` and the tap recognizer's `modifierFlags` (⇧⌘, ⌃⌥ measured).
- A second touch with tap count 2, 0.21 s after the first, is a double tap for a UIKit
  recognizer; SwiftUI's `onTapGesture(count: 2)` on a Text outside a list did not count it.

## Shake (iOS 27.2, iPhone 17 Pro simulator)

- `xcrun simctl notify_post <udid> com.apple.UIKit.SimulatorShake` (what Device › Shake posts)
  reaches the app: UIKit gives a shake `motionBegan` / `motionEnded` to the key window's first
  responder, and `super` passes it up the chain. In the sample, a first-responder UIKit view
  controller and the common `UIWindow` override behind SwiftUI's `.onShake` both counted it,
  and `UIApplication`'s own overrides (shake to undo) got it last. That is the default route.
- KIF's route, `-[UIApplication _sendMotionBegan:]` / `_sendMotionEnded:`, does not exist in
  iOS 27.2 (`apvt debug methods UIApplication` lists only `_motionEvent`, `_motionKeyWindow`
  and the shake-to-edit methods). `--direct` therefore takes `_motionEvent`, sets its subtype to
  a shake (`_setSubtype:`), and calls the first responder's `motionBegan` and, a turn later,
  `motionEnded` itself: the same calls, the same chain.
- The agent finds the first responder as UIKit finds the target of an action sent to nil (an
  action added to UIResponder under the agent's own name, sent with `sendAction(_:to: nil …)`);
  a view controller that is first responder is found too, which a walk of the views misses.
- Watching the deliveries: the overriding classes on the chain get their `motion…:withEvent:`
  replaced by a block that records the call and calls the original IMP; the binary of the
  original IMP (`dladdr`) tells the app's code from UIKit's.
- Right after a launch the sample's controller became first responder only after the agent
  had looked (`viewDidAppear` follows the push), so the shake reached an override that was not
  watched. Within 10 s of a launch the host now lets the screen settle (up to 3 s) first, and
  if the first responder still changes during the shake it prints a `note:` instead of a
  warning.
- Not reachable: apps that detect shakes from CoreMotion accelerometer data; the simulator
  has no sensor data.

## Environment

- `xcrun simctl bootstatus <udid> -b` boots an iOS 27.0 device headless in ~6 s.
- `simctl io <udid> screenshot` is at the screen scale (1206x2622 for 402x874pt).
- The launchd environment lasts until the simulator shuts down.

## Xcode's Run: not supported (measured, then dropped)

The third real Xcode Run stopped at `breakpoint 1.1 2.1 3.1`, and the hook's log had no entry from
Xcode at all. The project's `xcuserdata/…/xcdebugger/Breakpoints_v2.xcbkptlist` held three
`UIApplicationMain` symbolic breakpoints, one more per Run, each with
`continueAfterRunningActions = "No"` and no actions: **Xcode imports every breakpoint the
debugger creates into its own breakpoint list, without the LLDB commands, script callbacks or
auto-continue, and re-creates it from that list** — so any init-file breakpoint stops the app and
never runs. Xcode's own user-global breakpoints (with a debugger-command action and auto-continue)
or rewriting the process's `DYLD_INSERT_LIBRARIES` at the first stop were the remaining options;
the user chose to leave Xcode's Run out. `apvt setup` / `teardown` remove hooks earlier versions
installed; the imported breakpoints live in the project's Breakpoint navigator and are deleted
there (or with the `xcbkptlist`, Xcode closed).

What works with Xcode: build (and Run) from Xcode, stop, then `xcrun simctl launch <udid>
<bundle-id>`; the installed build launches with the agent.
