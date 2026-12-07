#!/bin/sh
# Build hub-viz (the server, viz.html embedded) and DelamainLive.saver (native, no WebKit) into ./build.
set -eu
cd "$(dirname "$0")"
command -v node >/dev/null 2>&1 || { echo "build.sh: node (18 or newer) is needed to bake the saver's city: saver/metal/bake.mjs runs assets/gl/main.js" >&2; exit 1; }
node -e 'process.exit(+(+process.versions.node.split(".")[0] < 18))' || { echo "build.sh: node $(node -v) is too old; baking the saver's city needs node 18 or newer" >&2; exit 1; }
saver=build/DelamainLive.saver
rm -rf "$saver"
mkdir -p "$saver/Contents/MacOS" "$saver/Contents/Resources"
go build -o build/hub-viz .
cp saver/Info.plist "$saver/Contents/Info.plist"
cp assets/*.png assets/*.jpg "$saver/Contents/Resources/"
cp saver/metal/*.metal "$saver/Contents/Resources/"   # compiled at run time: the Metal toolchain is a separate download
cp assets/gl/art/*.png "$saver/Contents/Resources/"   # ads and taxi sprites of the Metal city
# the static city, baked by the real main.js: city.bin (GPU buffers) and sim.json (simulation tables), METAL-PORT.md 2.2
node saver/metal/bake.mjs assets/gl "$saver/Contents/Resources"
# the live city's static data (LiveState): live-data.json, scene.json and the map pack, in the layout LiveStatic.load reads
mkdir -p "$saver/Contents/Resources/live/gl" "$saver/Contents/Resources/live/map"
cp assets/gl/live-data.json assets/gl/scene.json "$saver/Contents/Resources/live/gl/"
cp assets/map/pack.json "$saver/Contents/Resources/live/map/"
# a screen saver must be a loadable bundle (MH_BUNDLE): System Settings skips a dylib without a word
swiftc -O -swift-version 5 -parse-as-library -emit-executable -Xlinker -bundle -module-name DelamainLive \
  -target "$(uname -m)-apple-macos13" \
  -framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal -framework Accelerate \
  saver/*.swift saver/metal/*.swift -o "$saver/Contents/MacOS/DelamainLive"
codesign -s - --force "$saver"
echo "built: build/hub-viz $saver"
