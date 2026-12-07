#!/bin/zsh
# NetRunner golden journeys on the iOS Simulator (XCUITest).
# Usage: Scripts/nr-sim-journeys.sh [TestClass/testMethod ...]   (default: all journeys)
# Evidence: ~/reports/netrunner-device/evidence/<ts>-sim-journeys/ (screenshots, logs, xcresult)
set -u
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
setopt null_glob   # optional evidence files (golden-*.json) may be absent
ROOT=${0:A:h:h}
SIM=${NR_SIM:-NR-ProMax}
DD=${NR_DERIVED:-$HOME/code/netrunner-device-build}
OUT=$HOME/reports/netrunner-device/evidence/$(date +%Y%m%d-%H%M)-sim-journeys
BUNDLE=com.coinclubquincy.netrunner
mkdir -p $OUT
UDID=$(xcrun simctl list devices -j | python3 -c "import json,sys;print(next(d['udid'] for v in json.load(sys.stdin)['devices'].values() for d in v if d['name']=='$SIM'))")
xcrun simctl boot $UDID 2>/dev/null; xcrun simctl bootstatus $UDID -b >/dev/null
# Simulated Face ID: enrolled, and every prompt is matched (test device only).
xcrun simctl spawn $UDID notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
xcrun simctl spawn $UDID notifyutil -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl privacy $UDID grant microphone $BUNDLE 2>/dev/null
xcrun simctl privacy $UDID grant speech-recognition $BUNDLE 2>/dev/null

echo "build-for-testing…"
# (incremental; disk is tight, so module caches are not kept between runs)
xcodebuild -workspace $ROOT/PhoneClaw.xcworkspace -scheme PhoneClaw -configuration Debug \
  -destination "id=$UDID" -derivedDataPath $DD COMPILER_INDEX_STORE_ENABLE=NO build-for-testing > $OUT/build.log 2>&1 \
  || { echo "BUILD FAILED"; grep -E "error:" $OUT/build.log | head; exit 1; }
APP=$DD/Build/Products/Debug-iphonesimulator/PhoneClaw.app
# test-without-building installs the app; install here only if it has never been installed.
xcrun simctl get_app_container $UDID $BUNDLE data >/dev/null 2>&1 || xcrun simctl install $UDID $APP

# Audio fixtures: synthetic speech generated on this Mac, copied into the app's Documents.
DOCS=$(xcrun simctl get_app_container $UDID $BUNDLE data)/Documents
mkdir -p $DOCS
# Journeys create synthetic plans ("Task Library 12345", "Card Voice 12345"); the Board holds 24.
# Remove only those test-named plans (and untitled drafts) so runs don't hit the limit.
GRAPHS="${DOCS:h}/Library/Application Support/NetRunnerGraphs/graphs.json"
[ -f "$GRAPHS" ] && python3 - "$GRAPHS" <<'PY'
import json, re, sys
p = sys.argv[1]; g = json.load(open(p))
keep = [x for x in g if not re.fullmatch(r"(Task Library|Card Voice|TextStats|Text Stats) \d+|New goal graph", x.get("title", ""))]
if len(keep) != len(g):
    json.dump(keep, open(p, "w")); print(f"pruned {len(g) - len(keep)} test plans ({len(keep)} kept)")
PY
fixture() { say -v Samantha -o $OUT/$1.aiff "$2" && afconvert -f WAVE -d LEI16@16000 -c 1 $OUT/$1.aiff $DOCS/$1.wav && rm $OUT/$1.aiff; }
fixture j1-what-can-you-do "What can you do, and what is happening right now?"

( while true; do xcrun simctl spawn $UDID notifyutil -p com.apple.BiometricKit_Sim.pearl.match >/dev/null 2>&1; sleep 2; done ) &
MATCHER=$!
trap "kill $MATCHER 2>/dev/null" EXIT

# Gemma in the simulator swaps this 8 GB Mac; below ~2.5 GB free the swap starves and results
# are invalid (11-30: 0.4 tok/s, empty replies, ENOSPC). Refuse to start instead.
FREE_MB=$(df -m / | awk 'NR==2{print $4}')
if [ "$FREE_MB" -lt 2500 ]; then echo "not enough disk: ${FREE_MB} MB free (need 2500)"; exit 75; fi
ONLY=()
for t in "$@"; do ONLY+=(-only-testing:NetRunnerUITests/$t); done
# No names: every journey (the whole UI test target).
[ ${#ONLY[@]} -eq 0 ] && ONLY=(-only-testing:NetRunnerUITests)
echo "running journeys…"
[ -n "${NR_J7_OBJECTIVE:-}" ] && export TEST_RUNNER_NR_J7_OBJECTIVE=$NR_J7_OBJECTIVE
# J7 works in a disposable package on this Mac; the UI test learns its path from here.
J7ROOT=${NR_J7_ROOT:-$HOME/code/netrunner-sandbox/j7-tasklib}
export TEST_RUNNER_NR_J7_ROOT=$J7ROOT
xcodebuild -workspace $ROOT/PhoneClaw.xcworkspace -scheme PhoneClaw -configuration Debug \
  -destination "id=$UDID" -derivedDataPath $DD -resultBundlePath $OUT/result.xcresult \
  test-without-building ${ONLY[@]} > $OUT/test.log 2>&1
STATUS=$?
xcrun xcresulttool export attachments --path $OUT/result.xcresult --output-path $OUT/attachments >/dev/null 2>&1
xcrun simctl spawn $UDID cat "$DOCS/nr-perf.log" > $OUT/nr-perf.log 2>/dev/null || cp "$DOCS/nr-perf.log" $OUT/ 2>/dev/null
# J7 independent verification: the engineering result is checked outside the app.
# NR_J7_OBJECTIVE=textstats selects objective 2 (xcodebuild hands TEST_RUNNER_* to the test).
if [[ " $* " == *GoldenJourney7* ]]; then
  J7=$J7ROOT; [ "${NR_J7_OBJECTIVE:-}" = textstats ] && J7=$J7ROOT/objectives/textstats
  echo "objective: ${NR_J7_OBJECTIVE:-tasklib} ($J7)" > $OUT/j7-independent-verify.log
  ( cd $J7 && git log --oneline -3 && git status --short . && swift test ) >> $OUT/j7-independent-verify.log 2>&1
  echo "J7 independent swift test exit: $?" | tee -a $OUT/j7-independent-verify.log
  # Objective 2's evaluation-only rule, checked with a test kept outside the project.
  HIDDEN=$HOME/code/netrunner-sandbox/j7-hidden/${NR_J7_OBJECTIVE:-none}
  if [ -d "$HIDDEN" ]; then
    cp $HIDDEN/*.swift $J7/Tests/*Tests/
    ( cd $J7 && swift test ) > $OUT/j7-hidden-rule.log 2>&1
    echo "J7 hidden rule test exit: $?" | tee -a $OUT/j7-independent-verify.log
    for f in $HIDDEN/*.swift; do rm -f $J7/Tests/*Tests/$(basename $f); done
  fi
  ( cd $J7 && git diff . > $OUT/j7-claude-edit.diff )
  rm -rf $J7/.build
fi
# Model-lane evidence: golden reports, raw model outputs and the last prompt (debug simulator).
APPDOCS=$(ls -td "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Containers/Data/Application/"*/Documents 2>/dev/null | head -1)
[ -n "$APPDOCS" ] && cp "$APPDOCS"/golden-*.json "$APPDOCS/last-outputs.txt" "$APPDOCS/last-prompt.txt" $OUT/ 2>/dev/null
# The container found at start can be stale after install; the perf trace comes from the live one.
[ -n "$APPDOCS" ] && [ ! -s $OUT/nr-perf.log ] && cp "$APPDOCS/nr-perf.log" $OUT/nr-perf.log 2>/dev/null
[ -n "$APPDOCS" ] && mkdir -p $OUT/golden-prompts && cp "$APPDOCS"/golden-prompt-*.txt $OUT/golden-prompts/ 2>/dev/null
[ -n "$APPDOCS" ] && rm -f "$APPDOCS"/golden-*.json "$APPDOCS"/golden-prompt-*.txt
grep -E "Test Case .*(passed|failed)|error:|XCTAssert" $OUT/test.log | tail -30 > $OUT/SUMMARY.txt
cat $OUT/SUMMARY.txt
# Disk is tight: the module cache is rebuildable and regrows to ~0.9 GB per build.
rm -rf $DD/ModuleCache.noindex "$(getconf DARWIN_USER_CACHE_DIR)clang/ModuleCache"
# Gemma in the simulator causes heavy swap (disk); shut it down to release memory.
xcrun simctl shutdown $UDID 2>/dev/null
echo "evidence: $OUT (exit $STATUS)"
exit $STATUS
