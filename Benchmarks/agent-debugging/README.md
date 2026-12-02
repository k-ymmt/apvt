# Agent debugging benchmark: apvt vs no apvt

Measures how long, and how many tokens, a Claude Code agent (`claude -p`) needs to find and fix
planted layout bugs with and without apvt. Results of the first run (2026-12-01, Sonnet 5.5,
3 trials per task and condition): `results/metrics.json`; the prompts used: `results/*-1.prompt.txt`.

## Results

Means of 3 trials per cell, Sonnet 5.5, same prompts. `apvt` is 0.3.0; `apvt2` is 0.4.0 (short
`--help`, `apvt verify --baseline`, `--source`, scroll-view overflow), run against a second set of
no-apvt trials (`noapvt` 4-6). Every run fixed every planted bug; two no-apvt mac runs (2, 5)
left two `ambiguous-layout` warnings.

| task | condition | wall s | tokens | cost $ | turns |
|---|---|---|---|---|---|
| ios (SwiftUI) | apvt 0.3 / apvt 0.4 / no apvt (1-3) / no apvt (4-6) | 112 / 100 / 90 / 114 | 433k / 466k / 441k / 518k | 0.32 / 0.27 / 0.29 / 0.27 | 18 / 16 / 19 / 18 |
| ios2 (UIKit) | same | 84 / 77 / 163 / 176 | 370k / 419k / 892k / 748k | 0.23 / 0.23 / 0.44 / 0.42 | 18 / 14 / 28 / 24 |
| mac (AppKit) | same | 71 / 75 / 102 / 102 | 372k / 380k / 664k / 664k | 0.19 / 0.20 / 0.25 / 0.26 | 10 / 13 / 19 / 18 |

All 9 apvt 0.4 runs used `apvt verify` and `--source`, learned from `apvt --help` alone (the
prompt does not mention them). Against 0.3 they took fewer turns on iOS but about as long and as
many tokens: with 3 trials, differences under ~20% are within run-to-run noise.

### perf: apvt perf (0.8.0) on SwiftUI performance bugs (2026-12-02)

3 trials per condition, Sonnet 5.5, run side by side (`batch3.sh`), graded one at a time by
`grade.sh` + `perfgrade.py` with apvt perf 0.8.0 on the fixed build. `apvt` is the apvt of this
checkout (`newapvt-bin/`, 0.8.0); the prompt describes apvt as in the other tasks and does not
mention `apvt perf`. Raw numbers: `results/metrics-perf.json`, `results/perf-grades.json`.

| condition | wall s | tokens | cost $ | turns | builds | apvt calls | B1 rows | B2 summary on ticks | B3 toggle hitch | content same |
|---|---|---|---|---|---|---|---|---|---|---|
| apvt 0.8 (1/2/3) | 190 / 91 / 197 (mean 159) | 667k / 396k / 795k (619k) | 0.40 / 0.18 / 0.26 (0.28) | 19 / 12 / 19 (16.7) | 3.0 | 7.3 | 3/3 | 3/3 | 3/3 | 3/3 |
| no apvt (1/2/3) | 103 / 48 / 45 (mean 65) | 465k / 281k / 228k (325k) | 0.33 / 0.13 / 0.13 (0.20) | 12 / 9 / 8 (9.7) | 1.3 | 0 | 3/3 | 3/3 | 1/3 | 3/3 |

Every run found all three bugs by reading the two source files before measuring anything: the
code is small and the causes are visible in it. All 3 apvt runs then used `apvt perf` (without
reading `apvt --help`: they guessed the subcommand) to check the fix, and took longer and more
tokens for it (about 2.4× the time, 1.9× the tokens, 1.4× the cost; with 3 trials only the
direction is reliable, not the ratios). The one difference in outcome: 2 of 3 no-apvt runs cached
the summary lazily, so the first flip of the toggle still computed it on the main thread (one
~80 ms frame, B3 failed); no apvt run left that (one precomputed in a background task, two in
`init`). Whether measuring caused that is not shown by 3 trials. Two apvt runs met a rough edge:
`apvt tap '#tax-toggle'` taps the middle of the Toggle (its label), which does not flip a
SwiftUI switch on iOS; one run noticed and tapped the `Switch` node, one ended unsure whether the
toggle had flipped. Honest reading: on a task this small, apvt perf made the agent verify more
(and cost more), not find more; it should matter more where the cause is not visible in a short
file (many views, a library, a body slow only with real data).

## Tasks (`templates/`)

| task | app | planted bugs | prompt |
|---|---|---|---|
| `ios` | ShopApp, SwiftUI checkout screen | `.fixedSize()` overflow, truncated date, `.clipped()` note, SALE badge overlap, 9pt remove buttons | vague symptoms |
| `ios2` | ShopApp, UIKit order detail screen | conflicting height constraints, truncated subtitle, card clipping 11% of a label, total truncated by one digit | "an audit found several problems" |
| `perf` | ShopApp, SwiftUI orders screen (no layout bugs) | B1: 24 `OrderRow`s take the whole `ObservableObject` and re-evaluate on each 4 Hz courier tick; B2: `SpendingSummary` takes it too, so a ~45 ms body runs on every tick; B3: that body sorts and groups 50,000 past orders, so flipping "Prices include tax" hitches | "stutters when I flip 'Prices include tax', phone gets warm"; keep what it shows |
| `mac` | NoteSync, AppKit preferences window | truncated path, Choose… past the window edge, overlapping buttons, truncated notice (not reported) | three named symptoms + "any others" |

## Run

```bash
# two iPhone 17 Pro simulators: the first gets apvt, the second never does
A=$(xcrun simctl create bench-apvt com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
N=$(xcrun simctl create bench-noapvt com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
echo "$A $N" > sims.txt; xcrun simctl boot $A; xcrun simctl boot $N; apvt setup --device $A
./run.sh ios apvt 1          # one trial: <ios|ios2|mac> <apvt|apvt2|noapvt> <trial>
./batch.sh                   # every pair (edit the trial numbers inside)
./batch2.sh                  # apvt2 (newapvt-bin/apvt, built from this checkout) against noapvt 4-6
python3 metrics.py           # time, turns, tokens, cost, tool calls per run
./grade.sh ios-apvt-1        # rebuilds the run's code, apvt inspect + screenshot + diff into results/
./batch3.sh                  # perf: apvt 0.8 against noapvt, then grade.sh perf-* (needs newapvt-bin/apvt 0.8.0)
```

### perf grading (`grade.sh perf-*`, `perfgrade.py`)

Pass criteria, fixed before the trials: the build is launched on the apvt simulator, left 3 s,
then `apvt perf --for 3` (idle), `apvt tree`, `apvt perf -- apvt tap type:Switch` twice (the
switch itself: a tap on the Toggle's label does not flip it), `apvt tree` in between.

- B1: app view types named `*Row*` evaluated ≤ 24 times in the idle window (unfixed: 312).
- B2: types named `*Spending*|*Summary*|*Stat*` evaluated ≤ 2 times idle and 0 slow frames idle (unfixed: 13 × ~50 ms, 13 slow frames).
- B3: in both toggle windows, worst frame < 60 ms and no app body over 16 ms per evaluation (unfixed: 73 ms, 46 ms bodies). The switch's own animation costs one ~45 ms frame with no app work, hence 60 ms, not 33.
- Content: every text on screen (but the courier distance) equal to the unfixed app's, with tax on and off, and the tap changed at least 20 amounts.

Checked before the trials: the unfixed template fails B1-B3; a hand fix (`reference/perf-handfix.diff`, values instead of the store, the courier in the banner's own state, both summaries computed once in `init`) passed all of it three times out of three; a partial fix (summary takes values, body still slow) passes B2 only. `batch3.sh` removes ShopApp from both simulators before each pair, so no trial starts with an earlier trial's fixed build.

The `noapvt` condition puts `noapvt-bin/` (an `apvt` that says "command not found") first on PATH
and uses the simulator without apvt setup. Both conditions get the same build, install, launch and
screenshot commands; MCP servers, skills, web tools and subagents are off.
