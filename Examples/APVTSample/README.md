# APVTSample

Screens with the layout mistakes AI agents tend to make, plus screens that are right. Open one
directly with `-screen <name>`: `xcrun simctl launch booted dev.apvt.sample -screen pricing`.

| screen | planted | apvt reports |
|---|---|---|
| profile | `.fixedSize()` on a long name pushes the card past the screen; the Follow button is squeezed to 0pt | `wider-than-screen` (names the `.fixedSize`), `squeezed`, `offscreen` ×2 |
| pricing | three `.frame(width: 150)` columns in a 402pt screen | `wider-than-screen` (names the three frames), `offscreen` ×2 |
| badge | a badge moved onto the title with `.offset`; a description in `.frame(height: 20)` | `overlap`, `truncated` |
| header | a header title under the status bar (`.ignoresSafeArea` on the content) | `unsafe-area` |
| form | a 14x14 help button (also low-contrast text, which apvt does not check) | `small-target` |
| divider | a `Divider()` alone in an `HStack`, meant as a horizontal rule (beside correct ones: between two texts, in a `VStack`, stretched in an overlay) | `lone-divider` |
| uikit | fixed 420pt label, single-line label in 160pt, label outside a clipping card, overlapping buttons, conflicting widths | `offscreen`, `truncated`, `clipped`, `overlap`, `broken-constraint` |
| settings | — (a Form) | nothing |
| feed | — (vertical and horizontal ScrollViews; on iOS 26 and later, one-character texts with `.lineHeight(.multiple(factor: 1.6))` and selectable cells of a Grid) | nothing |
| network | — (loads `Examples/api` from `http://localhost:18765`: `cd Examples/api && python3 -m http.server 18765`; `-api <url>` for another) | nothing; `apvt net rewrite` / `mock` / `fail` change what it shows |
| trouble | — (buttons that freeze the main thread for 2 s, crash with a Swift runtime error, raise an NSException) | `apvt tap '#freeze'` then `apvt logs --level hang`; `apvt tap '#crash-swift'` then `apvt crash` |
| perf | — (not layout: a counter that ticks 10×/s, 20 rows that take the whole `ObservableObject` but show a property that never changes, a row that takes the value, a view whose body works ~30 ms, flipped every second and by `#toggle-slow`) | `apvt perf`: slow-body SlowSummary, over-invalidation ModelRow, slow-frames; `apvt perf -- apvt tap '#toggle-slow'` |
| keys | — (not layout: Save with ⌘S `.keyboardShortcut`, a Name field with `.onKeyPress(.upArrow)`, an Email field without autocorrection, a UIKit label that shows its touch event's and tap recognizer's `modifierFlags` and counts double taps; an iPad simulator shows it best) | `apvt key cmd+s`, `apvt key up a b tab`, `apvt tap '#keys-uikit-tap' --modifiers cmd,shift`, `--double`; `apvt flow flows/keys.yml` |
| shake | — (not layout: a SwiftUI counter fed by the common `UIWindow` `motionEnded` override and `.onShake`, and a UIKit view controller that is first responder and counts `motionEnded` before passing it on) | `apvt shake`, `apvt shake --direct`; `apvt flow flows/shake.yml` |

`project.yml` generates the Xcode project: `xcodegen generate`.
