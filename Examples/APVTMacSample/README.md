# APVTMacSample

The macOS counterpart of `Examples/APVTSample`: screens with the layout mistakes AI agents tend
to make, plus screens that are right, each in a fixed 420x520pt window. Open one directly with
`-screen <name>`: `apvt launch path/to/APVTMacSample.app -- -screen pricing`.

| screen | planted | apvt reports |
|---|---|---|
| profile | `.fixedSize()` on a long name pushes the card past the window; the Follow button is squeezed to 0pt | `wider-than-screen` (names the `.fixedSize`), `squeezed`, `offscreen` ×4 |
| pricing | three `.frame(width: 150)` columns in a 420pt window | `wider-than-screen` (names the three frames), `offscreen` ×2 |
| badge | a badge moved onto the title with `.offset`; a description in `.frame(height: 16)` + `.clipped()` | `overlap`, `truncated` |
| header | a one-line title next to `.fixedSize()` buttons | `truncated` |
| form | a hint sharing a row with two `.fixedSize()` buttons, left narrower than its longest word (also low-contrast, which apvt does not check) | `squeezed` |
| divider | a `Divider()` alone in an `HStack`, meant as a horizontal rule (beside correct ones: between two texts, in a `VStack`, stretched in an overlay) | `lone-divider` |
| appkit | fixed 440pt label, single-line label in 160pt, label outside a clipping card, overlapping buttons, conflicting widths | `offscreen`, `truncated`, `clipped`, `overlap`, `broken-constraint` |
| settings | — (a grouped Form) | nothing |
| feed | — (vertical and horizontal ScrollViews; on macOS 26 and later, one-character texts with `.lineHeight(.multiple(factor: 1.6))` and selectable cells of a Grid) | nothing |
| network | — (loads `Examples/api` from `http://localhost:18765`: `cd Examples/api && python3 -m http.server 18765`) | nothing; `apvt net rewrite` / `mock` / `fail` change what it shows |
| trouble | — (buttons that freeze the main thread for 2 s, crash with a Swift runtime error, raise an NSException) | `apvt tap '#freeze'` then `apvt logs --level hang`; `apvt tap '#crash-swift'` then `apvt crash` |
| perf | — (not layout: a counter that ticks 10×/s, 20 rows that take the whole `ObservableObject` but show a property that never changes, a row that takes the value, a view whose body works ~30 ms, flipped every second and by `#toggle-slow`) | `apvt perf`: slow-body SlowSummary, over-invalidation ModelRow, slow-frames; `apvt perf -- apvt tap '#toggle-slow'` |
| keys | — (not layout: Save with ⌘S `.keyboardShortcut`, menu `Keys › Clear Counters` ⇧⌘K and `Bigger` ⌘+, two text fields, an `.onKeyPress` row, `NSEvent.modifierFlags` and `TapGesture().modifiers(.command)` targets, a double-click target, a context menu, a multi-select List) | `apvt key cmd+s cmd+shift+k tab`, `apvt tap 'text:Row 3' --modifiers cmd`, `--double`, `--right`; `apvt flow flows/keys.yml` |

The iOS sample's header and form plant `unsafe-area` and `small-target`; those rules are off on
macOS, so the two screens here plant what a Mac window gets wrong instead.

`-inspector YES` also opens a second window and `-sheet YES` a sheet, for `--window`:

```bash
apvt launch path/to/APVTMacSample.app -- -screen profile -inspector YES
apvt inspect --window "Profile card"
```

The app is sandboxed and signed to run locally, as Xcode's macOS app template makes one, so its
agent answers over pipes. `project.yml` generates the Xcode project: `xcodegen generate`.
