#!/bin/sh
# Build the unmodified v4.7.5 launcher against the installed UTM frameworks.
set -eu
S=${COMMANDCODE_SCRATCHPAD:?}; F=/Applications/UTM.app/Contents/Frameworks
mkdir -p "$S/vm-launch"
cd "$S/vm-launch"
for f in main.c Bootstrap.c Bootstrap.h; do curl -fLsS --retry 2 "https://raw.githubusercontent.com/utmapp/UTM/v4.7.5/QEMULauncher/$f" -o "$f"; done
clang main.c Bootstrap.c -Wl,-rpath,"$F" -o launcher
printf '<plist version="1.0"><dict><key>com.apple.security.hypervisor</key><true/></dict></plist>\n' > hvf.plist
codesign -s - --force --entitlements hvf.plist launcher
printf '#!/bin/sh\nexec "%s/vm-launch/launcher" "%s/qemu-x86_64-softmmu.framework/qemu-x86_64-softmmu" -L /Applications/UTM.app/Contents/Resources/qemu "$@"\n' "$S" "$F" > qemu
chmod +x qemu
./qemu -version
