# TODO

- iOS: a Text with no declared font is guessed from its frame's height, and the guess is off on
  iOS 27.2 (iPhone 17): a plain body `Text("a")` (17pt, 9x20.3) is taken for 16pt, and Texts in
  a Grid with `.font(.system(size: 15))` on the Grid for 13pt — that font does not reach them
  as a `FontHint` (`SwiftUIDebugParser.convert`). Widths come out a little small, so a
  truncation can be missed. These texts have their attributed string in the debug data
  (`text/cache/string`) but no text storage to read the font from (`Agent/Shared/TextStorage.swift`
  only covers TextKit 2 texts); UIKit's description there has the family and the size
  (`font-family: ".SFUI-Regular"; … font-size: 15.00pt`).
- Parser: a selectable Text (`.textSelection(.enabled)`) with a modifier of its own (for
  example `.accessibilityIdentifier`) is not reported as a Text, on macOS and on iOS (there the
  node comes out as `.padding` > `ModifiedContent #id label:"a"`). On macOS the frame is on the
  modifier, the Text is frameless below it, and the only framed node under it
  (`AppKitTextSelectionHighlight`, same frame) replaces the wrapper in
  `SwiftUIDebugParser.convert` (the "holds exactly one node with the same frame" fold), so the
  text is never checked. Seen with `Text("値").font(…).lineHeight(…).textSelection(.enabled)
  .accessibilityIdentifier("selectable")`; without a modifier on the Text (set on a Grid around
  it) the Text is there, with the highlight as its child.
- Parser: `Text("A ") + Text("approved")` (concatenated Texts) is not reported as a Text on
  either platform (`AccessibilityAttachmentModifier #id label:"A approved"`): the parser finds
  no string in its storage (`SwiftUIDebugParser.textString`), so it is never measured. For a
  TextKit 2 text the storage the agent reads has the whole string (`Agent/Shared/TextStorage.swift`,
  which leaves a string in several fonts alone).
- Agent: two TextKit 2 texts with the same string, font name and size whose fonts differ in
  something else (`.monospacedDigit()` on one "111111") are both measured in the plain face
  (`TextStorage.font(of:named:size:)` answers nil for them): the node of a storage is not
  known. The tabular one comes out narrower than it is drawn (45pt for 62pt).
- Analyzer: `truncated` checks only the width when a frame is less than 1.5 line heights tall,
  so a text with explicit line breaks ("a\na\na\na") in a one-line frame is not reported
  (`Analyzer.truncated`, the `oneLine` branch). Older than the line height work, which only
  moved where "one line" ends for texts with a line height of their own. Found by the review
  of the issue #1 fix; needs the required height compared in that branch too, then both
  samples checked.
- Fixture: `mac-sample-form.json` numbers `#hint` @14, the app today (macOS 27.0.1, with the
  released 0.8.1 too) @15. `AnalyzerTests.macExpected` still passes on the recording;
  re-record it (`Tests/APVTCoreTests/Support.swift`) and update the expected numbers.
- Parser: a Text laid out with TextKit 2 (`.lineHeight(…)`, a selectable one) still reads a
  relative date as formatting it now gives, not as drawn (issue #15 is fixed only for texts
  whose attributed string is in the debug data, `ResolvedText.drawnString`).
  `Agent/Shared/TextStorage.swift` reads the storage's string but hands the parser only its
  font and paragraph style; passing the string too (and setting `TextInfo.drawn`) would cover
  it. Left out of the #15 fix for lack of a live check on that path.
- iOS: `Text(date, style: .relative)` (SwiftUI redraws it every second) has no drawn string in
  its `StyledTextContentView` and takes accessibility's string, read a moment after the frame:
  a snapshot can report `truncated` for it now and then ("2分 3秒" in a frame laid out for
  "2分 2秒"). Seen while checking issue #15; not reproducible on demand.
