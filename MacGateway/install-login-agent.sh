#!/bin/bash
# Installs NetRunner Gateway as a persistent companion: app in ~/Applications, started at
# login and restarted if it exits abnormally. Workspace and Build permissions stay host-side
# in the app's Claude Code settings (allow:/build: lines); nothing here widens them.
# Usage: bash install-login-agent.sh        Remove: bash install-login-agent.sh --remove
set -e
cd "$(dirname "$0")"
LABEL=ai.phoneclaw.gateway.agent
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DEST="$HOME/Applications/NetRunner Gateway.app"
OLD="$HOME/Applications/PhoneClawGateway.app"   # pre-rename install; same bundle id, settings and pairings
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if [ "$1" = "--remove" ]; then rm -f "$PLIST"; echo "removed login agent (app left at $DEST)"; exit 0; fi
bash build-app.sh
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/NetRunnerGateway"
# The log holds event names and provider ids only, but stays owner-only; the gateway empties it
# past 5 MiB when it starts.
chmod 700 "$HOME/Library/Logs/NetRunnerGateway"
touch "$HOME/Library/Logs/NetRunnerGateway/gateway.log"; chmod 600 "$HOME/Library/Logs/NetRunnerGateway/gateway.log"
rm -rf "$DEST" "$OLD"; cp -R "NetRunner Gateway.app" "$DEST"; rm -rf "NetRunner Gateway.app"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/PhoneClawGateway</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string></dict>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/NetRunnerGateway/gateway.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/NetRunnerGateway/gateway.log</string>
</dict></plist>
PL
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed: $DEST (starts at login; label $LABEL)"
echo "Same Mac identity and pairings as before. If macOS asks to use the keychain, click Always Allow."
