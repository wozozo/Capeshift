#!/bin/bash
# Builds the Release app, swaps it for the current one and restarts Capeshift.
set -euo pipefail
cd "$(dirname "$0")/.."

app="$PWD/DerivedData/Build/Products/Release/Capeshift.app"
# Built apart from the app in use, which keeps running if the build fails.
derived="$PWD/.build/replace-app"
built="$derived/Build/Products/Release/Capeshift.app"

xcodebuild -quiet -project Capeshift.xcodeproj -scheme Capeshift -configuration Release \
    -derivedDataPath "$derived" build
codesign --verify --deep --strict "$built"

if pgrep -xq Capeshift; then
    # A normal quit, never a kill, so that Capeshift can restore the mouse and microphone.
    osascript -e 'tell application id "com.wozozo.Capeshift" to quit'
    for _ in {1..60}; do
        pgrep -xq Capeshift || break
        sleep 0.5
    done
    if pgrep -xq Capeshift; then
        echo "Capeshift did not quit, so it was not replaced." >&2
        exit 1
    fi
fi

mkdir -p "$(dirname "$app")"
rm -rf "$app"
# Moved, not copied, so that macOS never finds two apps with the same bundle ID.
mv "$built" "$app"

# -n because Launch Services may still list the app that just quit.
env -u ELECTRON_RUN_AS_NODE open -n "$app"
for _ in {1..20}; do
    if pid=$(pgrep -xn Capeshift); then
        echo "Replaced and started $app (PID $pid)"
        exit 0
    fi
    sleep 0.5
done
echo "Replaced $app, but it did not start." >&2
exit 1
