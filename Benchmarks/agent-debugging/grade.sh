#!/bin/zsh
# usage: grade.sh <run name>  — builds the run's final code and reports apvt findings (sequential use only)
B=${0:A:h}; NAME=$1; DIR=$B/runs/$NAME; read A N < $B/sims.txt
OUT=$B/results/grade-$NAME
if [[ $NAME == ios* ]]; then
  xcodebuild -project $DIR/ShopApp.xcodeproj -scheme ShopApp -destination "id=$A" -derivedDataPath $B/gradebuild/$NAME build -quiet 2>&1 | grep -E "error:" 
  APP=$B/gradebuild/$NAME/Build/Products/Debug-iphonesimulator/ShopApp.app
  apvt launch $APP --device $A --wait 30 -- -screen $([[ $NAME == ios2-* ]] && echo order || echo checkout) >/dev/null 2>&1; sleep 3
  apvt inspect --device $A --app dev.bench.shop --wait 15 --fail-on never > $OUT.txt 2>&1
  xcrun simctl io $A screenshot $OUT.png >/dev/null 2>&1
else
  BUNDLE=$(grep -m1 -o 'dev.bench.notesync[.a-z0-9]*' $DIR/NoteSync.xcodeproj/project.pbxproj)
  xcodebuild -project $DIR/NoteSync.xcodeproj -scheme NoteSync -destination 'platform=macOS,arch=arm64' -derivedDataPath $B/gradebuild/$NAME build -quiet 2>&1 | grep -E "error:"
  pkill -f "$DIR/build"; pkill -f "gradebuild/$NAME"
  apvt launch $B/gradebuild/$NAME/Build/Products/Debug/NoteSync.app >/dev/null 2>&1
  apvt inspect --app $BUNDLE --fail-on never > $OUT.txt 2>&1
  apvt screenshot $OUT.png --app $BUNDLE >/dev/null 2>&1
  pkill -f "gradebuild/$NAME"
fi
head -12 $OUT.txt
(cd $B/templates && diff -ru ${NAME%%-*}/Sources $DIR/Sources) > $OUT.diff
