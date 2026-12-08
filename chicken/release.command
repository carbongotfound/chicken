#!/bin/bash
# Final universal build and DMG (for the MacBook), then updates the one installed app here in place and relaunches it.
cd "$(dirname "$0")"
pkill -x Chicken 2>/dev/null; sleep 0.3
bash build.sh > build.log 2>&1; echo "EXIT $?" >> build.log
tail -3 build.log
grep -q "BUILD OK" build.log || exit 1
ditto build/Chicken.app /Applications/Chicken.app
codesign --verify /Applications/Chicken.app && echo "installed"
# the build copy stays out of LaunchServices so System Settings only lists the installed app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/build/Chicken.app" 2>/dev/null
rm -rf build/Chicken.app
open /Applications/Chicken.app
echo "done: dist/Chicken.dmg"
