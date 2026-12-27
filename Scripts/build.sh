#!/bin/sh
# Builds the app into ./build. Usage: Scripts/build.sh [Debug|Release]
set -eu
# The Release C++ overlay uses physical paths.
cd -P "$(dirname "$0")/.."

CONFIGURATION=${1:-Debug}
case "$CONFIGURATION" in
  Debug) product="OhMyShot Dev" ;;
  Release) product="OhMyShot" ;;
  *) echo "Usage: Scripts/build.sh [Debug|Release]" >&2; exit 2 ;;
esac

# The project is generated from project.yml: make it when it is missing and again when project.yml has changed
# since, or a checkout that was generated before (before the Share extension target, say) would build without
# the targets added since.
Scripts/bootstrap.sh --if-needed

# The text reader links MLX (Packages/OhMyShotVLM), whose Metal kernels only Xcode's Metal Toolchain compiles; without
# it the build fails deep in mlx-swift, so say so first.
if ! xcodebuild -showComponent MetalToolchain 2>/dev/null | grep -q "Status: installed"; then
  echo "Xcode's Metal Toolchain isn't installed. Install it with: xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi

# The repository can live in a file-provider folder (iCloud Desktop & Documents), which tags existing
# bundles with Finder info that codesign then rejects ("resource fork, Finder information, or similar
# detritus not allowed"); clear it from earlier builds first.
for app in "build/Build/Products/$CONFIGURATION"/*.app "build/Build/Products/$CONFIGURATION"/*.appex; do
  if [ -d "$app" ]; then xattr -cr "$app"; fi
done

if [ "$CONFIGURATION" = Release ]; then
  python3 -I Scripts/pack-mlx-kernels.py
  set -- -xcconfig Config/ReleaseBuild.xcconfig
else
  set --
fi
xcodebuild \
  -project OhMyShot.xcodeproj \
  -scheme OhMyShot \
  -configuration "$CONFIGURATION" \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build \
  "$@" \
  -quiet \
  build

if [ "$CONFIGURATION" = Release ]; then
  python3 -I Scripts/compact-frameworks.py --local-build
fi

# An older product name may still exist beside this build.
app="build/Build/Products/$CONFIGURATION/$product.app"
if [ ! -x "$app/Contents/MacOS/$product" ]; then
  echo "Build did not produce the expected executable in $app" >&2
  exit 1
fi
printf '%s\n' "$app"
