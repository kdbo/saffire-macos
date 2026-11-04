#!/bin/bash
# Installs only the development-signed bundle, with SIP enabled.
set -euo pipefail
APP="${1:-./ASFW.app}"
# Consume the complete output: grep -q can close the pipe early and cause
# SIGPIPE (exit 141) in the producer when pipefail is enabled.
csrutil status | grep -Fx 'System Integrity Protection status: enabled.' >/dev/null || {
  echo 'SIP must be fully enabled. This installer does not change security settings.' >&2
  exit 1
}
codesign --verify --deep --strict "$APP"
INFO="$APP/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" = be.kdbo.saffire ]
codesign -dv "$APP" 2>&1 | grep -Fx 'TeamIdentifier=63NB2F4S55' >/dev/null
[ -f "$APP/Contents/embedded.provisionprofile" ]
[ -f "$APP/Contents/Library/SystemExtensions/be.kdbo.saffire.driver.dext/embedded.provisionprofile" ]
DEST=/Applications/SaffireDevelopment.app
[ ! -e "$DEST" ] || { echo "$DEST exists; preserve or remove it manually before installing." >&2; exit 1; }

# A previously installed copy may still be running, and macOS lets a running
# app bundle be moved out from under it. `open` then matches on bundle
# identifier rather than path, so it would just re-activate that surviving
# instance - typically now sitting in the install temp dir - and the user ends
# up driving the OLD app, which reports that it is not in /Applications and can
# never activate. Insist on a clean slate instead of racing it.
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")
# Match the app executable, not the bundle id: the bundle id is a substring of
# the *driver extension's* process (be.kdbo.saffire.driver), which must never be
# targeted here. Matching the executable path also catches the renamed
# SaffireDevelopment-previous.app copy, which is the instance that actually
# causes the stale-window problem.
APP_PROCESS="/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$INFO")"
osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null 2>&1 || true
for _ in $(seq 50); do
  pgrep -f "$APP_PROCESS" >/dev/null 2>&1 || break
  sleep 0.2
done
if pgrep -f "$APP_PROCESS" >/dev/null 2>&1; then
  echo 'A previous SaffireDevelopment.app is still running and did not quit.' >&2
  echo 'Quit it (or kill the process printed below) and re-run this installer:' >&2
  pgrep -fl "$APP_PROCESS" >&2
  exit 1
fi

if [ -w /Applications ]; then
  ditto "$APP" "$DEST"
else
  sudo ditto "$APP" "$DEST"
fi
open "$DEST"
# Report what actually launched: if this does not name $DEST, an older instance
# won the bundle-identifier match and the app on screen is not the one just
# installed.
sleep 1
echo 'Running app:'
pgrep -fl "$APP_PROCESS" || echo '  (not yet running)'
echo 'Use Driver Management in the app to request activation; approve through macOS when prompted.'
