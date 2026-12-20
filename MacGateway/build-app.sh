#!/bin/bash
# Packages the SwiftPM executable as NetRunner Gateway.app (Info.plist with Local Network/Bonjour,
# main window and menu bar). Usage: bash build-app.sh, then open "NetRunner Gateway.app".
set -e
cd "$(dirname "$0")"

echo "[1/4] swift build -c release …"
swift build -c release

# Regenerate the icon only when it is missing; a checked-in AppIcon.icns is used as is
# (git checkout mtimes made the PNG look newer and forced a Pillow dependency).
if [ ! -f "Assets/AppIcon.icns" ]; then
  if [ -d "Assets/AppIcon.iconset" ]; then
    echo "[icon] iconutil → AppIcon.icns"
    iconutil -c icns "Assets/AppIcon.iconset" -o "Assets/AppIcon.icns"
  else
    echo "[icon] generating AppIcon.icns …"
    python3 "Assets/generate_mac_icon.py"
  fi
fi

APP="NetRunner Gateway.app"
echo "[2/4] assembling $APP …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp ".build/release/PhoneClawGateway" "$APP/Contents/MacOS/PhoneClawGateway"
cp ".build/release/NetRunnerBuildWorker" "$APP/Contents/MacOS/netrunner-build-worker"
cp "Info.plist" "$APP/Contents/Info.plist"
cp "Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
copied_resource_bundle=0
for bundle in ".build/release/"*.bundle ".build/"*/release/*.bundle; do
  if [ -d "$bundle" ]; then
    bundle_name="$(basename "$bundle")"
    if [ ! -d "$APP/Contents/Resources/$bundle_name" ]; then
      cp -R "$bundle" "$APP/Contents/Resources/"
      copied_resource_bundle=1
    fi
  fi
done
if [ ! -f "$APP/Contents/Resources/AppIcon.icns" ]; then
  echo "error: missing $APP/Contents/Resources/AppIcon.icns" >&2
  exit 1
fi
if [ "$copied_resource_bundle" -eq 0 ]; then
  echo "[warn] no SwiftPM resource bundle found; using AppIcon.icns from the main bundle"
fi
touch "$APP"

# NR_SIGN_IDENTITY: a code-signing identity on this Mac (e.g. "Apple Development: Name (ID)"). A real
# identity keeps the keychain's "Always Allow" valid across rebuilds; unset, the app is signed ad hoc.
SIGN_ID="${NR_SIGN_IDENTITY:--}"
echo "[3/4] signing with ${SIGN_ID/#-/ad hoc identity} …"
codesign --force --sign "$SIGN_ID" "$APP" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --strict "$APP"

echo "[4/4] done → $(pwd)/$APP"
echo "run: open \"$APP\"  (first launch asks for Local Network access; click Allow)"
