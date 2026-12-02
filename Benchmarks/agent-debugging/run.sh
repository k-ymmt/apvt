#!/bin/zsh
# usage: run.sh <ios|ios2|perf|mac> <apvt|apvt2|noapvt> <trial>
set -u
B=${0:A:h}
PLAT=$1 COND=$2 T=$3
NAME=$PLAT-$COND-$T
DIR=$B/runs/$NAME
rm -rf $DIR; mkdir -p $B/runs $B/results
ls $B/templates/$PLAT/*.xcodeproj >/dev/null 2>&1 || (cd $B/templates/$PLAT && xcodegen generate -q)
cp -R $B/templates/$PLAT $DIR
read A N < $B/sims.txt
if [[ $PLAT == ios* || $PLAT == perf ]]; then
  if [[ $COND == apvt* ]]; then UDID=$A; else UDID=$N; fi
  BUNDLE=dev.bench.shop
  if [[ $PLAT == ios ]]; then SCREEN=checkout
  PROMPT="You are working on ShopApp, a SwiftUI iOS app in the current directory.

Bug report from QA: \"On iPhone 17 Pro the checkout screen looks broken: things are cut off or overlap, and some controls are hard to use.\"

Find and fix all layout problems on the checkout screen (Sources/). Do not change texts, prices or behaviour."
  elif [[ $PLAT == perf ]]; then SCREEN=orders
  PROMPT="You are working on ShopApp, a SwiftUI iOS app in the current directory.

Bug report from users: \"The Orders screen stutters, especially when I flip 'Prices include tax', and my phone gets warm while the screen is open.\"

Make the Orders screen smooth (Sources/). Do not change what it shows: texts, amounts, the live courier distance, or behaviour."
  else SCREEN=order
  PROMPT="You are working on ShopApp, an iOS app in the current directory (the order detail screen is UIKit).

Bug report from QA: \"We audited the order detail screen on iPhone 17 Pro and it has several layout problems. Please find and fix all of them.\"

Find and fix all layout problems on the order detail screen (Sources/). Do not change texts, amounts or behaviour."
  fi
  PROMPT+="

Environment:
- Use only the simulator $UDID (already booted, iPhone 17 Pro).
- Build: xcodebuild -project ShopApp.xcodeproj -scheme ShopApp -destination 'id=$UDID' -derivedDataPath ./build build -quiet
- Install: xcrun simctl install $UDID ./build/Build/Products/Debug-iphonesimulator/ShopApp.app
- Open the $SCREEN screen: xcrun simctl terminate $UDID $BUNDLE; xcrun simctl launch $UDID $BUNDLE -screen $SCREEN
- Screenshot: xcrun simctl io $UDID screenshot shot.png (view it with the Read tool)"
  if [[ $COND == apvt* ]]; then PROMPT+="
- The apvt command line is installed and already set up on this simulator. It shows the running app's live view tree, frames and layout issues: apvt inspect --device $UDID, apvt query @N, apvt tree, apvt screenshot file.png, apvt rules, apvt --help."; fi
else
  BUNDLE=dev.bench.notesync.$COND
  sed -i '' "s/dev.bench.notesync;/$BUNDLE;/g" $DIR/NoteSync.xcodeproj/project.pbxproj
  PROMPT="You are working on NoteSync, an AppKit macOS app in the current directory (bundle id $BUNDLE).

Bug report from users: \"The Preferences window looks broken: the download folder path is cut off, the Choose… button sticks out of the window, and the buttons at the bottom overlap.\"

Fix these and any other layout problems in the Preferences window (Sources/). Do not change texts or behaviour.

Environment:
- Build: xcodebuild -project NoteSync.xcodeproj -scheme NoteSync -destination 'platform=macOS,arch=arm64' -derivedDataPath ./build build -quiet
- The app: ./build/Build/Products/Debug/NoteSync.app (quit a running copy before relaunching: pkill -f '$DIR/build')
- Screenshots: screencapture -x (e.g. -l <windowID> or -R x,y,w,h); view them with the Read tool."
  if [[ $COND == apvt* ]]; then PROMPT+="
- The apvt command line is installed. It launches the app with an agent and shows the live view tree, frames and layout issues of its key window: apvt launch ./build/Build/Products/Debug/NoteSync.app, apvt inspect --app $BUNDLE, apvt query @N, apvt tree, apvt screenshot file.png, apvt rules, apvt --help."; fi
fi
PROMPT+="

Verify your fixes in the running app before you finish. End with a short list: each problem you found and how you fixed it."
print -r -- "$PROMPT" > $B/results/$NAME.prompt.txt
EXTRA_PATH=""
[[ $COND == noapvt ]] && EXTRA_PATH="$B/noapvt-bin:"
# apvt2: the apvt built from this checkout (swift build -c release; cp .build/release/apvt newapvt-bin/)
[[ $COND == apvt2 ]] && EXTRA_PATH="$B/newapvt-bin:"
# perf needs apvt perf (0.8.0): its apvt condition uses the apvt of this checkout too
[[ $PLAT == perf && $COND == apvt* ]] && EXTRA_PATH="$B/newapvt-bin:"
cd $DIR; pkill -x NoteSync
START=$(date +%s)
PATH="$EXTRA_PATH$PATH" claude -p "$PROMPT" --model sonnet \
  --output-format stream-json --verbose \
  --allowedTools "Bash Read Edit Write Glob Grep" \
  --disallowedTools "WebFetch WebSearch Agent Task" \
  --strict-mcp-config --disable-slash-commands \
  --max-budget-usd 8 > $B/results/$NAME.jsonl 2> $B/results/$NAME.stderr
END=$(date +%s)
echo "$NAME wall=$((END-START))s" >> $B/results/wall.txt
