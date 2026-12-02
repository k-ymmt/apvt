# apvt perf: measurements

What `apvt perf` reads, and what was measured before building it (December 2026, macOS 27.0 and
the iOS 27.2 simulator, Examples/APVT*Sample's perf screen and a probe app with the same views).

## Source: AttributeGraph's profiler (private API)

SwiftUI keeps its view graph in AttributeGraph
(`/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph`, loaded by every
SwiftUI app). It exports, on macOS 27 and in the iOS 27.2 simulator:

| symbol | used | notes |
|---|---|---|
| `AGGraphResetProfile(graph)` | yes | `nil`: every graph. Zeroes the nodes' and the graphs' update counts (not `transaction_count`). |
| `AGGraphStartProfiling(graph)` / `AGGraphStopProfiling(graph)` | yes | `nil`: every graph, also graphs made while profiling. |
| `AGGraphArchiveJSON(name)` | yes | writes `$TMPDIR/<name>` (the app container's tmp in a sandbox and in the simulator) and logs `Wrote graph data to …` on stderr; 0.07–0.6 s, 300–1500 KB. |
| `AGGraphGetCounter(nil, …)` | **no** | crashes with a nil graph. |

The agent looks them up with `dlsym` on the first `apvt perf`; if one is missing it answers
`cannot measure` and the host says so. Apple can change or remove them in any release.

### The archive

`{version, counters, graphs: [{id, update_count, change_count, update_total, transaction_count,
types: [{id, name, size, flags, value}], nodes: [{id, type, flags, desc, value, profile?}],
edges: [{src, dst, flags?}], subgraphs}]}`

- `node.type` and `edge.src` / `edge.dst` are **indices** (into `types`, `nodes`), not ids.
- A body node's type is `DynamicBody<ViewBodyAccessor<X>, MainThreadFlags>` or
  `StaticBody<…>` (`ModifierBodyAccessor<X>` for a `ViewModifier`); `X` has no module and keeps
  its generic arguments (`Button<Text>`).
- Only nodes updated while profiling have `profile: {update_count, update_total (seconds),
  change_count, changed_total}`.
- Each ForEach row is its own node; its input edge comes from a `ForEachChild<…>` node whose
  `value` is the row view's description (`ModelRow(_model: …, index: 3)`). The agent keeps only
  a number from it (`index 3`).
- Node values are the app's data (texts, model contents). The agent never sends them: only type
  names, counts and that row number leave the archive, which is deleted right after reading.

### What the counts mean

- `update_count` of a body node: evaluations of `body`. `update_total`: time in them.
- `change_count < update_count`: the body ran and produced the same result. On macOS this was
  exact (a row reading an unchanged property: 0 changes of 25 updates); in the simulator it was
  not (3 of 25). apvt shows it as `same` and words over-invalidation as "likely".
- The graph's `update_count` / `update_total` count every attribute (layout, display lists, …).

## Telling the app's views from SwiftUI's

The archive's names have no module. The agent reads the `__swift5_types` records of every image
loaded from the app bundle (executable, `.debug.dylib`, embedded frameworks: packages too) and
marks a body whose type is among them as `app`. Non-generic SwiftUI types are recognised with
`_typeByName`; generic ones (`Button<Label>`, `ScrollView<…>`) and private ones are left
unmarked. The host lists and judges only `app` types (all of them if none is found);
`--all` shows the rest.

## Frames

A `CADisplayLink` (iOS) / `NSView.displayLink` of the key window (macOS) on the main run loop
records the interval before each frame. A body that blocks the main thread for 30 ms delays
the next callback by as much: the slow frames lined up one to one with a 30 ms body (every
second, +1.05 s +2.11 s +3.16 s). Intervals over 33.4 ms (a frame missed at 60 Hz) are slow.
The archive has no time per evaluation, so "the likely cause" pairs slow frames with bodies
slower than a frame by count, not by time.

While the window is open the agent notes when it holds the main thread itself (a snapshot for
`--settle` or `inspect`); slow frames that overlap are counted
apart and left out. Taps and typing run the app's code and are not left out.

## Overhead

Nothing runs until `apvt perf`: no symbol lookup, no display link. While profiling, SwiftUI
times every attribute update (the perf screen: ~4,000 updates in 3 s, ~190 ms of them).
Archiving and reading at stop takes 0.1–0.6 s on the main thread, after the window closed.
The agent sets `SWIFTUI_VIEW_DEBUG` for `inspect`, so every app measured by apvt records
SwiftUI's debug data too: absolute times are a little higher than in a plain run; compare
measurements with each other, not with Instruments.

## Expected on the sample's perf screen (`apvt perf`: 3.3–3.5 s)

| view | macOS 27.0 | iOS 27.2 simulator |
|---|---|---|
| ModelRow (20, whole ObservableObject) | 300–340 updates, same 100% | 340 updates, same 88–100% (varies by run) |
| CounterLabel (10×/s) | 31–32 | 33–34 |
| SlowSummary (~30 ms body, 1×/s) | 3–4 × 35–38 ms | 3–4 × 33 ms |
| ValueRow (takes the value) | 0 (not listed) | 0 |
| slow frames | one per SlowSummary evaluation, 1 s apart | the same |

Clean screens (feed, appkit) report 0 evaluations, 0 slow frames and no findings.
