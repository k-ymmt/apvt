# Agent debugging benchmark: apvt vs no apvt

Measures how long, and how many tokens, a Claude Code agent (`claude -p`) needs to find and fix
planted layout bugs with and without apvt. Results of the first run (2026-12-01, Sonnet 5.5,
3 trials per task and condition): `results/metrics.json`; the prompts used: `results/*-1.prompt.txt`.

## Tasks (`templates/`)

| task | app | planted bugs | prompt |
|---|---|---|---|
| `ios` | ShopApp, SwiftUI checkout screen | `.fixedSize()` overflow, truncated date, `.clipped()` note, SALE badge overlap, 9pt remove buttons | vague symptoms |
| `ios2` | ShopApp, UIKit order detail screen | conflicting height constraints, truncated subtitle, card clipping 11% of a label, total truncated by one digit | "an audit found several problems" |
| `mac` | NoteSync, AppKit preferences window | truncated path, Choose… past the window edge, overlapping buttons, truncated notice (not reported) | three named symptoms + "any others" |

## Run

```bash
# two iPhone 17 Pro simulators: the first gets apvt, the second never does
A=$(xcrun simctl create bench-apvt com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
N=$(xcrun simctl create bench-noapvt com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
echo "$A $N" > sims.txt; xcrun simctl boot $A; xcrun simctl boot $N; apvt setup --device $A
./run.sh ios apvt 1          # one trial: <ios|ios2|mac> <apvt|noapvt> <trial>
./batch.sh                   # every pair (edit the trial numbers inside)
python3 metrics.py           # time, turns, tokens, cost, tool calls per run
./grade.sh ios-apvt-1        # rebuilds the run's code, apvt inspect + screenshot + diff into results/
```

The `noapvt` condition puts `noapvt-bin/` (an `apvt` that says "command not found") first on PATH
and uses the simulator without apvt setup. Both conditions get the same build, install, launch and
screenshot commands; MCP servers, skills, web tools and subagents are off.
