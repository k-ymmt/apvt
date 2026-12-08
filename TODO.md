# TODO

- iOS: a Text with `.lineHeight(…)` still gets a guessed font (issue #1 was fixed for macOS
  only). On an iPhone 17 simulator (iOS 27.2) a body "a" with `.lineHeight(.multiple(factor:
  1.6))` or `.exact(points: 40)`, and a 15pt "値" in a selectable Grid, are reported `squeezed`
  — as warnings since the guessed-font rule, but they are drawn whole. `Agent/iOS/Collector.swift`
  parses `makeViewDebugData` as it is; look whether its data names the text storage the way
  macOS does (`"<NSTextContentStorage: 0x…>"`, see `TextStorage` in
  `Agent/macOS/SwiftUIDebugData.swift`) and read the `UIFont` and paragraph style from it. In
  the same run the `.font(.system(size: 15))` set on the Grid did not reach its Texts as a
  `FontHint`. `Agent/iOS/TextMeasure.swift` `fill` also overwrites a line height the parser set.
- Parser: a selectable Text (`.textSelection(.enabled)`) with a modifier of its own (for
  example `.accessibilityIdentifier`) is not reported as a Text on macOS. The frame is on the
  modifier, the Text is frameless below it, and the only framed node under it
  (`AppKitTextSelectionHighlight`, same frame) replaces the wrapper in
  `SwiftUIDebugParser.convert` (the "holds exactly one node with the same frame" fold), so the
  text is never checked. Seen with `Text("値").font(…).lineHeight(…).textSelection(.enabled)
  .accessibilityIdentifier("selectable")`; without a modifier on the Text (set on a Grid around
  it) the Text is there, with the highlight as its child.
- Analyzer: `truncated` checks only the width when a frame is less than 1.5 line heights tall,
  so a text with explicit line breaks ("a\na\na\na") in a one-line frame is not reported
  (`Analyzer.truncated`, the `oneLine` branch). Older than the line height work, which only
  moved where "one line" ends for texts with a line height of their own. Found by the review
  of the issue #1 fix; needs the required height compared in that branch too, then both
  samples checked.
- Fixture: `mac-sample-form.json` numbers `#hint` @14, the app today (macOS 27.0.1, with the
  released 0.8.1 too) @15. `AnalyzerTests.macExpected` still passes on the recording;
  re-record it (`Tests/APVTCoreTests/Support.swift`) and update the expected numbers.
