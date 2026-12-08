#!/bin/bash
# Builds Chicken Remote (for the MacBook, in dist/ChickenRemote.zip) and mbctl (the Mac mini relay),
# then starts the relay watching link/inbox. Both share a secret key made here once (Key.swift), so only they can talk.
cd "$(dirname "$0")"
exec > build.log 2>&1
set -e
mkdir -p build dist link
[ -f Key.swift ] || echo "let sharedKey = \"$(openssl rand -hex 32)\"" > Key.swift
chmod 600 Key.swift
FLAGS="-O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0"
xcrun swiftc $FLAGS Shared.swift Key.swift Client.swift -o build/mbctl \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Client-Info.plist
build/mbctl selftest
APP=build/ChickenRemote.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
xcrun swiftc $FLAGS Shared.swift Key.swift Agent.swift -o "$APP/Contents/MacOS/ChickenRemote"
cp Agent-Info.plist "$APP/Contents/Info.plist"
ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
codesign --force --sign "${ID:--}" build/mbctl
rm -f dist/ChickenRemote.zip; ditto -c -k --norsrc --keepParent "$APP" dist/ChickenRemote.zip
echo "signed with: ${ID:-ad-hoc}"
pkill -f "build/mbctl watch" || true
nohup "$PWD/build/mbctl" watch "$PWD/link" > "$PWD/link/relay.log" 2>&1 &
disown
echo "BUILD OK, relay running"
