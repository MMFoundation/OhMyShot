#!/bin/sh
# Experimental Intel source build. Keep this project and products apart from the arm64 release.
set -eu
cd -P "$(dirname "$0")/.."
configuration=${1:-Debug}
case "$configuration" in
  Debug) name="OhMyShot Dev" ;;
  Release) name=OhMyShot ;;
  *) echo 'Usage: Scripts/build-intel.sh [Debug|Release]' >&2; exit 2 ;;
esac
mkdir -p build/Intel
python3 -I Scripts/intel-project.py
xcodegen generate --quiet --spec build/Intel/project.json --project-root . --project .
pins=OhMyShotIntel.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$pins"
cp Config/Package.resolved "$pins/Package.resolved"
# Clear Finder metadata from incremental Intel products before Xcode signs the app and Share extension.
products="build/Intel/Build/Products/$configuration"
if [ -d "$products" ]; then
  find "$products" -maxdepth 1 -type d \( -name '*.app' -o -name '*.appex' -o -name '*.bundle' \) -exec /usr/bin/xattr -crs {} +
fi
xcodebuild -project OhMyShotIntel.xcodeproj -scheme OhMyShot \
  -configuration "$configuration" -destination 'generic/platform=macOS' \
  -derivedDataPath build/Intel ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO \
  -quiet build
app="build/Intel/Build/Products/$configuration/$name.app"
contents="$app/Contents"
# Catch an embedded helper, extension or framework built only for the host.
for binary in "$contents"/MacOS/* "$contents"/PlugIns/*.appex/Contents/MacOS/* "$contents"/Frameworks/*.framework; do
  if [ -d "$binary" ]; then binary="$binary/$(basename "$binary" .framework)"; fi
  xcrun lipo -verify_arch x86_64 "$binary"
done
if [ -n "$(plutil -extract SUFeedURL raw "$contents/Info.plist")" ] || [ -e "$contents/Resources/mlx-swift_Cmlx.bundle" ]; then
  echo "Unexpected Apple silicon updater feed or MLX bundle in Intel build" >&2
  exit 1
fi
codesign --verify --deep --strict "$app"
echo "$app"
