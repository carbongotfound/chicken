#!/bin/bash
# Dev loop: builds the test version straight into /Applications/Chicken.app, updating that one app in place
# (same app, same signature, so macOS keeps its permissions), renders snapshots and relaunches it with logging.
cd "$(dirname "$0")"
pkill -x Chicken 2>/dev/null; sleep 0.3
APP=/Applications/Chicken.app ARCHS=arm64 SWIFT_FLAGS="-D CHICKEN_TEST" NO_DMG=1 bash build.sh > build.log 2>&1; echo "EXIT $?" >> build.log
tail -3 build.log
grep -q "BUILD OK" build.log || exit 1
# forget any older copies so System Settings only ever lists the one in Applications
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for old in "$PWD/build/Chicken.app" "$PWD/dist/Chicken.app"; do "$LSREG" -u "$old" 2>/dev/null; done
rm -rf snap; ./build/Chicken-arm64 --snapshot "$PWD/snap" >> build.log 2>&1
: > run.log
open --stdout "$PWD/run.log" --stderr "$PWD/run.log" /Applications/Chicken.app
echo "Chicken is running"
