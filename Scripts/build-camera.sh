#!/bin/sh
# Build the optional CMIO extension, or its signed host. This script never activates a camera.
set -eu
cd -P "$(dirname "$0")/.."

usage() {
  echo "Usage: Scripts/build-camera.sh [--check] [Debug|Release]" >&2
  exit 2
}

check=no
if [ "${1:-}" = --check ]; then
  check=yes
  shift
fi
[ "$#" -le 1 ] || usage
configuration=${1:-Debug}
case "$configuration" in
  Debug) name="OhMyShot Dev" ;;
  Release) name=OhMyShot ;;
  *) usage ;;
esac

if [ "$check" = yes ]; then
  python3 -I Scripts/camera-project.py --configuration "$configuration" --check
  xcodegen generate --quiet --spec build/Camera/check.json --project-root . --project .
  root=build/Camera/Check
  xcodebuild -project OhMyShotCameraCheck.xcodeproj -scheme CameraExtension \
    -configuration "$configuration" -destination 'generic/platform=macOS' -derivedDataPath "$root" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    CODE_SIGN_IDENTITY=- PROVISIONING_PROFILE_SPECIFIER= -jobs 2 -quiet build
  set -- "$root/Build/Products/$configuration/"*.systemextension
  [ "$#" -eq 1 ] && [ -d "$1" ] || { echo "Expected one camera extension in $root" >&2; exit 1; }
  extension=$1
  # Finder metadata on an incremental build can prevent even ad hoc signing.
  # Only clean the generated standalone check bundle. Leave installed and signed builds alone.
  [ ! -L "$extension" ] || { echo "Unexpected symlink at $extension" >&2; exit 1; }
  /usr/bin/xattr -crs "$extension"
  # Sign only this standalone build product, with no identity or entitlements.
  codesign --force --sign - --timestamp=none "$extension"
  codesign --verify --strict "$extension"
else
  python3 -I Scripts/pack-mlx-kernels.py --prepare
  python3 -I Scripts/camera-project.py --configuration "$configuration"
  xcodegen generate --quiet --spec build/Camera/project.json --project-root . --project .
  pins=OhMyShotCamera.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
  mkdir -p "$pins"
  cp Config/Package.resolved "$pins/Package.resolved"
  root=build/Camera/Host
  xcodebuild -project OhMyShotCamera.xcodeproj -scheme OhMyShot \
    -configuration "$configuration" -destination 'generic/platform=macOS' -derivedDataPath "$root" -quiet build
  app="$root/Build/Products/$configuration/$name.app"
  host=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
  extension="$app/Contents/Library/SystemExtensions/$host.camera.systemextension"
  codesign --verify --deep --strict "$app"
  python3 -I Scripts/camera-project.py --verify "$app"
  echo "$app"
fi
info="$extension/Contents/Info.plist"
identifier=$(plutil -extract CFBundleIdentifier raw "$info")
[ "$(basename "$extension")" = "$identifier.systemextension" ]
[ "$(plutil -extract CFBundlePackageType raw "$info")" = SYSX ]
[ "$(plutil -extract OMSHostBundleIdentifier raw "$info").camera" = "$identifier" ]
[ -n "$(plutil -extract CMIOExtension.CMIOExtensionMachServiceName raw "$info")" ]
echo "$extension"
