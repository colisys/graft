#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WORK=${G1_FRAMEWORK_WORK:-/private/tmp/g1-framework-src}
OUT=${G1_FRAMEWORK_OUT:-$ROOT/frameworks}
JOBS=${JOBS:-8}

WEBKIT_REPO=https://github.com/utmapp/WebKit.git
WEBKIT_COMMIT=ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10
VULKAN_HEADERS_REV=v1.4.337
VULKAN_LOADER_REPO=osy/Vulkan-Loader
VULKAN_LOADER_COMMIT=6df86907be582927507637f3f6003ea58bc34517
MOLTENVK_REPO=utmapp/MoltenVK
MOLTENVK_COMMIT=b5680e33d7dca891667adea0b4c35ffe905d1a66

fetch_tar() {
    name=$1
    repo=$2
    rev=$3
    dest=$4
    if [ -d "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
        echo "source present: $dest"
        return
    fi
    rm -rf "$dest"
    mkdir -p "$dest"
    tarball="$WORK/$name.tar.gz"
    if [ ! -s "$tarball" ]; then
        curl -fL --retry 5 --retry-all-errors -o "$tarball" \
            "https://codeload.github.com/$repo/tar.gz/$rev"
    fi
    tar -xzf "$tarball" -C "$dest" --strip-components=1
    echo "fetched: $dest"
}

fetch_webkit() {
    if [ -f "$WORK/WebKit.git/.source_complete" ]; then
        echo "source present: $WORK/WebKit.git"
        return
    fi
    rm -rf "$WORK/WebKit.git"
    mkdir -p "$WORK/WebKit.git"
    git -C "$WORK/WebKit.git" init -q
    git -C "$WORK/WebKit.git" remote add origin "$WEBKIT_REPO"
    git -C "$WORK/WebKit.git" config core.sparseCheckout true
    printf 'Source/ThirdParty/ANGLE/\nConfigurations/\nTools/ccache/\n' \
        > "$WORK/WebKit.git/.git/info/sparse-checkout"
    if git -C "$WORK/WebKit.git" fetch --depth 1 --filter=blob:none origin "$WEBKIT_COMMIT" \
       && git -C "$WORK/WebKit.git" checkout FETCH_HEAD; then
        touch "$WORK/WebKit.git/.source_complete"
        echo "fetched: $WORK/WebKit.git"
        return
    fi
    echo "git sparse fetch failed; downloading ANGLE tree via GitHub API" >&2
    rm -rf "$WORK/WebKit.git"
    mkdir -p "$WORK/WebKit.git"
    python3 - "utmapp/WebKit" "$WEBKIT_COMMIT" "$WORK/WebKit.git" <<'PY'
import concurrent.futures
import json
import os
import pathlib
import sys
import time
import urllib.parse
import urllib.request

repo, commit, dest = sys.argv[1:4]
api = f"https://api.github.com/repos/{repo}/git/trees/"
headers = {"User-Agent": "g1-build-frameworks"}

def get_json(url):
    for attempt in range(10):
        try:
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.load(resp)
        except Exception as exc:
            if attempt == 9:
                raise
            time.sleep(min(3, 0.5 * (attempt + 1)))

def collect(parts):
    path = "/".join(parts)
    sha = commit
    for part in parts:
        data = get_json(api + sha)
        item = next(e for e in data["tree"] if e["path"] == part and e["type"] == "tree")
        sha = item["sha"]
    data = get_json(api + sha + "?recursive=1")
    if data.get("truncated"):
        raise RuntimeError(f"tree truncated: {path}")
    return [(f"{path}/{e['path']}", e["mode"]) for e in data["tree"] if e["type"] == "blob"]

files = []
for parts in (("Source", "ThirdParty", "ANGLE"), ("Configurations",), ("Tools", "ccache")):
    files.extend(collect(parts))
print(f"downloading {len(files)} WebKit ANGLE files", flush=True)
root = pathlib.Path(dest)

def download(item):
    path, mode = item
    url = f"https://raw.githubusercontent.com/{repo}/{commit}/" + urllib.parse.quote(path)
    out = root / path
    out.parent.mkdir(parents=True, exist_ok=True)
    for attempt in range(12):
        try:
            with urllib.request.urlopen(url, timeout=300) as resp:
                data = resp.read()
            out.write_bytes(data)
            if mode == "100755":
                os.chmod(out, 0o755)
            return path
        except Exception:
            if attempt == 11:
                raise
            time.sleep(min(2, 0.25 * (attempt + 1)))

done = 0
with concurrent.futures.ThreadPoolExecutor(max_workers=24) as pool:
    futures = [pool.submit(download, item) for item in files]
    for fut in concurrent.futures.as_completed(futures):
        fut.result()
        done += 1
        if done % 500 == 0 or done == len(files):
            print(f"  {done}/{len(files)}", flush=True)
PY
    touch "$WORK/WebKit.git/.source_complete"
    echo "fetched: $WORK/WebKit.git (GitHub API)"
}

mkdir -p "$WORK" "$OUT"

fetch_tar Vulkan-Headers KhronosGroup/Vulkan-Headers "$VULKAN_HEADERS_REV" "$WORK/Vulkan-Headers"
fetch_tar Vulkan-Loader "$VULKAN_LOADER_REPO" "$VULKAN_LOADER_COMMIT" "$WORK/Vulkan-Loader"
fetch_tar MoltenVK "$MOLTENVK_REPO" "$MOLTENVK_COMMIT" "$WORK/MoltenVK"
fetch_webkit

mkdir -p "$WORK/MoltenVK/External"
fetch_tar cereal USCiLab/cereal a56bad8bbb770ee266e930c95d37fff2a5be7fea "$WORK/MoltenVK/External/cereal"
fetch_tar Vulkan-Headers-MV KhronosGroup/Vulkan-Headers 6aefb8eb95c8e170d0805fd0f2d02832ec1e099a "$WORK/MoltenVK/External/Vulkan-Headers"
fetch_tar SPIRV-Cross utmapp/SPIRV-Cross 84173e8d2ba913b65276062d90e8c19dcbc0136d "$WORK/MoltenVK/External/SPIRV-Cross"
fetch_tar SPIRV-Headers KhronosGroup/SPIRV-Headers b824a462d4256d720bebb40e78b9eb8f78bbb305 "$WORK/MoltenVK/External/SPIRV-Headers"
fetch_tar SPIRV-Tools KhronosGroup/SPIRV-Tools 262bdab48146c937467f826699a40da0fdfc0f1a "$WORK/MoltenVK/External/SPIRV-Tools"
fetch_tar Vulkan-Tools KhronosGroup/Vulkan-Tools 013058f74e2356347f8d9317233bc769816c9dfb "$WORK/MoltenVK/External/Vulkan-Tools"
fetch_tar Volk zeux/Volk 59660878571aa99e3c9a366bb1d19fdcd701f0e7 "$WORK/MoltenVK/External/Volk"
if [ ! -d "$WORK/MoltenVK/External/SPIRV-Tools/external/spirv-headers/include" ]; then
    mkdir -p "$WORK/MoltenVK/External/SPIRV-Tools/external"
    cp -R "$WORK/MoltenVK/External/SPIRV-Headers" "$WORK/MoltenVK/External/SPIRV-Tools/external/spirv-headers"
fi

if [ ! -f "$WORK/Vulkan-Loader/build/loader/vulkan.framework/Versions/A/vulkan" ]; then
    cmake -S "$WORK/Vulkan-Headers" -B "$WORK/Vulkan-Headers/build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$WORK/vk-headers-install"
    cmake --build "$WORK/Vulkan-Headers/build" -j "$JOBS"
    cmake --install "$WORK/Vulkan-Headers/build"
    cmake -S "$WORK/Vulkan-Loader" -B "$WORK/Vulkan-Loader/build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$WORK/vk-loader-install" \
        -DVULKAN_HEADERS_INSTALL_DIR="$WORK/vk-headers-install" \
        -DBUILD_TESTS=OFF -DUPDATE_DEPS=OFF -DLOADER_CODEGEN=OFF
    cmake --build "$WORK/Vulkan-Loader/build" -j "$JOBS"
    cmake --install "$WORK/Vulkan-Loader/build"
fi

rm -rf "$OUT/vulkan.1.framework"
mkdir -p "$OUT/vulkan.1.framework/Versions/A/Resources"
cp "$WORK/Vulkan-Loader/build/loader/vulkan.framework/Versions/A/vulkan" \
    "$OUT/vulkan.1.framework/Versions/A/vulkan.1"
install_name_tool -id '@rpath/vulkan.1.framework/vulkan.1' \
    "$OUT/vulkan.1.framework/Versions/A/vulkan.1"
cat > "$OUT/vulkan.1.framework/Versions/A/Resources/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>English</string>
<key>CFBundleExecutable</key><string>vulkan.1</string>
<key>CFBundleIdentifier</key><string>com.utmapp.vulkan.1</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>vulkan.1</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.4.337</string>
<key>CFBundleVersion</key><string>1.4.337</string>
</dict></plist>
EOF
ln -sfn A "$OUT/vulkan.1.framework/Versions/Current"
ln -sfn Versions/Current/vulkan.1 "$OUT/vulkan.1.framework/vulkan.1"
ln -sfn Versions/Current/Resources "$OUT/vulkan.1.framework/Resources"
codesign --force --sign - --timestamp=none "$OUT/vulkan.1.framework" >/dev/null 2>&1 || true

MV_SRC="$WORK/MoltenVK"
MV_XCFWK="$MV_SRC/Package/Release/MoltenVK/dynamic/MoltenVK.xcframework/macos-x86_64/MoltenVK.framework"
MV_DYLIB="$MV_SRC/Package/Release/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
if [ ! -d "$MV_XCFWK" ] && [ ! -f "$MV_DYLIB" ]; then
    python3 - "$MV_SRC/fetchDependencies" "$MV_SRC/fetchDependencies.local" <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
start = src.index('function update_repo() {')
end = src.index('\n}\n', start) + 3
new = '''function update_repo() {
\techo "Using existing $1 at $3"
\tif [ -d "$1" ]; then return 0; fi
\techo "Missing $1" >&2
\texit 1
}
'''
out = src[:start] + new + src[end:]
out = out.replace('xcodebuild "$@"', 'xcodebuild ARCHS="x86_64" ONLY_ACTIVE_ARCH="NO" "$@"')
Path(sys.argv[2]).write_text(out)
PY
    chmod +x "$MV_SRC/fetchDependencies.local"
    (cd "$MV_SRC" && ./fetchDependencies.local --macos -v)
    (cd "$MV_SRC" && xcodebuild build -project MoltenVKPackaging.xcodeproj \
        -scheme "MoltenVK Package (macOS only)" -destination "generic/platform=macOS" \
        -configuration Release ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO \
        GCC_PREPROCESSOR_DEFINITIONS='$(inherited) ')
fi

rm -rf "$OUT/MoltenVK.framework"
if [ -d "$MV_XCFWK" ]; then
    cp -R "$MV_XCFWK" "$OUT/MoltenVK.framework"
    install_name_tool -id '@rpath/MoltenVK.framework/MoltenVK' \
        "$OUT/MoltenVK.framework/Versions/A/MoltenVK"
else
    mkdir -p "$OUT/MoltenVK.framework/Versions/A/Resources"
    cp "$MV_DYLIB" "$OUT/MoltenVK.framework/Versions/A/MoltenVK"
    install_name_tool -id '@rpath/MoltenVK.framework/MoltenVK' \
        "$OUT/MoltenVK.framework/Versions/A/MoltenVK"
    cat > "$OUT/MoltenVK.framework/Versions/A/Resources/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>English</string>
<key>CFBundleExecutable</key><string>MoltenVK</string>
<key>CFBundleIdentifier</key><string>com.utmapp.MoltenVK</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>MoltenVK</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
    ln -sfn A "$OUT/MoltenVK.framework/Versions/Current"
    ln -sfn Versions/Current/MoltenVK "$OUT/MoltenVK.framework/MoltenVK"
    ln -sfn Versions/Current/Resources "$OUT/MoltenVK.framework/Resources"
fi
codesign --force --sign - --timestamp=none "$OUT/MoltenVK.framework" >/dev/null 2>&1 || true

ANGLE_SRC="$WORK/WebKit.git/Source/ThirdParty/ANGLE"
ANGLE_LIB="$ANGLE_SRC/ANGLE.xcarchive/Products/usr/local/lib"
if [ ! -f "$ANGLE_LIB/libEGL.dylib" ] || [ ! -f "$ANGLE_LIB/libGLESv2.dylib" ]; then
    (cd "$ANGLE_SRC" && xcodebuild archive -archivePath ANGLE.xcarchive -scheme ANGLE \
        -sdk macosx -arch x86_64 -configuration Release \
        -derivedDataPath "$ANGLE_SRC/.derived" \
        WEBCORE_LIBRARY_DIR=/usr/local/lib NORMAL_UMBRELLA_FRAMEWORKS_DIR= \
        CODE_SIGNING_ALLOWED=NO GCC_TREAT_WARNINGS_AS_ERRORS=NO \
        IPHONEOS_DEPLOYMENT_TARGET=15.0 MACOSX_DEPLOYMENT_TARGET=12.0 \
        XROS_DEPLOYMENT_TARGET=1.0)
fi
for name in EGL GLESv2; do
    rm -rf "$OUT/$name.framework"
    mkdir -p "$OUT/$name.framework/Versions/A/Resources"
    cp "$ANGLE_LIB/lib$name.dylib" "$OUT/$name.framework/Versions/A/$name"
    install_name_tool -id "@rpath/$name.framework/$name" \
        "$OUT/$name.framework/Versions/A/$name"
    cat > "$OUT/$name.framework/Versions/A/Resources/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>com.utmapp.$name</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>12.0</string>
</dict></plist>
EOF
    ln -sfn A "$OUT/$name.framework/Versions/Current"
    ln -sfn "Versions/Current/$name" "$OUT/$name.framework/$name"
    ln -sfn Versions/Current/Resources "$OUT/$name.framework/Resources"
    codesign --force --sign - --timestamp=none "$OUT/$name.framework" >/dev/null 2>&1 || true
done

{
    echo "G1 source-built frameworks"
    echo "WebKit/ANGLE: $WEBKIT_REPO $WEBKIT_COMMIT"
    echo "Vulkan-Loader: $VULKAN_LOADER_REPO $VULKAN_LOADER_COMMIT"
    echo "Vulkan-Headers: KhronosGroup/Vulkan-Headers $VULKAN_HEADERS_REV"
    echo "MoltenVK: $MOLTENVK_REPO $MOLTENVK_COMMIT"
    echo "MoltenVK deps: cereal a56bad8, Vulkan-Headers 6aefb8e, SPIRV-Cross 84173e8,"
    echo "  SPIRV-Headers b824a46, SPIRV-Tools 262bdab, Vulkan-Tools 013058f, Volk 5966087"
    echo "Built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    for f in EGL GLESv2 vulkan.1 MoltenVK; do
        case $f in
            vulkan.1) rel="vulkan.1.framework/Versions/A/vulkan.1" ;;
            *) rel="$f.framework/Versions/A/$f" ;;
        esac
        (cd "$OUT" && shasum -a 256 "$rel")
    done
} > "$OUT/MANIFEST.txt"
cat "$OUT/MANIFEST.txt"
