#!/bin/zsh
# NetRunner biometric + fresh-install journeys on one simulator, with the host driving the simulated
# sensor the way each journey needs it (an XCUITest cannot signal BiometricKit_Sim itself).
#
# Usage: Scripts/nr-sim-biometric-journeys.sh <simulator-udid> [--fresh]
#   --fresh  uninstall and reinstall NetRunner first (USE ONLY on a test simulator with no pairing:
#            it deletes the app's data), then run the fresh-install journeys before enrolling.
# Env: NR_DERIVED (derived data with a build-for-testing product; default ~/NetRunnerRelease/sim-dd)
#
# Phases: [fresh] unenrolled -> enrolled + failed scans (cancel/mismatch) -> enrolled + matches.
# Face ID devices are signalled through pearl.*, Touch ID devices through fingerTouch.*.
set -u
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
ROOT=${0:A:h:h}
UDID=${1:?simulator udid}
FRESH=${2:-}
DD=${NR_DERIVED:-$HOME/NetRunnerRelease/sim-dd}
BUNDLE=com.coinclubquincy.netrunner
OUT=$HOME/reports/netrunner-device/evidence/$(date +%Y%m%d-%H%M%S)-biometric-$UDID
mkdir -p $OUT
CLASS=NetRunnerUITests/NRSmokeJourneyTests
TYPE=$(xcrun simctl list devices -j | python3 -c "import json,sys;print(next(d['deviceTypeIdentifier'] for v in json.load(sys.stdin)['devices'].values() for d in v if d['udid']=='$UDID'))")
case $TYPE in *iPhone-SE*|*iPhone-8*) SENSOR=fingerTouch; MODALITY="Touch ID" ;; *) SENSOR=pearl; MODALITY="Face ID" ;; esac
export TEST_RUNNER_NR_EXPECT_BIOMETRIC=$MODALITY   # journeys assert this exact modality
echo "device $UDID ($TYPE) sensor=$SENSOR evidence=$OUT"
xcrun simctl boot $UDID 2>/dev/null; xcrun simctl bootstatus $UDID -b >/dev/null

run() {  # run <label> <test...>
  local label=$1; shift
  local args=(); for t in "$@"; do args+=(-only-testing:$CLASS/$t); done
  xcodebuild test-without-building -workspace $ROOT/NetRunner.xcworkspace -scheme NetRunner \
    -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath $DD \
    -resultBundlePath $OUT/$label.xcresult $args > $OUT/$label.log 2>&1
  grep -E "Test Case .* (passed|failed)" $OUT/$label.log | sed -E "s/.*NRSmokeJourneyTests /[$label] /; s/\]'//"
}
signal() {  # signal <match|nomatch> -> background loop pid in $SIGNALLER
  ( while true; do xcrun simctl spawn $UDID notifyutil -p com.apple.BiometricKit_Sim.$SENSOR.$1 >/dev/null 2>&1; sleep 3; done ) &
  SIGNALLER=$!
}
enroll() {
  xcrun simctl spawn $UDID notifyutil -s com.apple.BiometricKit.enrollmentChanged $1
  xcrun simctl spawn $UDID notifyutil -p com.apple.BiometricKit.enrollmentChanged
}

if [[ $FRESH == --fresh ]]; then
  xcrun simctl uninstall $UDID $BUNDLE 2>/dev/null
  xcrun simctl install $UDID $DD/Build/Products/Debug-iphonesimulator/PhoneClaw.app
  enroll 0
  run fresh testTapUnlockReachesSetup testAutoUnlockReachesIntegratedSetup testOpensARCConnectivity \
      testUnavailableBiometricsFailClosed
fi
enroll 1
run modality testLockReflectsDeviceBiometricModality
signal nomatch
run failed-scan testRealBiometricCancelStaysLocked testAuthenticationHandoffRealBiometricCancel testRealBiometricMismatchStaysLocked
kill $SIGNALLER
signal match
run match testRealBiometricMatchUnlocks testAuthenticationHandoffRealBiometricResume
kill $SIGNALLER
