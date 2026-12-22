#!/bin/bash
# The application target is not part of the package's unit-test graph. Exercise its real
# delivery path with a synthetic frame and a private pasteboard on either architecture.
set -euo pipefail
cd "$(dirname "$0")/.."
architecture=arm64
project=OhMyShot
build="$PWD/build/Build"
builder=Scripts/build.sh
if [[ "${1:-}" == --intel ]]; then
    shift
    architecture=x86_64
    project=OhMyShotIntel
    build="$PWD/build/Intel/Build"
    builder=Scripts/build-intel.sh
fi
if [[ "${1:-}" != --no-build ]]; then "$builder" Debug; fi

products="$build/Products/Debug"
objects="$build/Intermediates.noindex/$project.build/Debug/OhMyShot.build/Objects-normal/$architecture"
work=$(mktemp -d "${TMPDIR:-/tmp}/ohmyshot-delivery.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# Reuse the exact objects and private frameworks linked into Debug, replacing only the application entry point.
grep -v '/OhMyShotApp.o$' "$objects/OhMyShot Dev.LinkFileList" > "$work/objects"
embedded="$products/OhMyShot Dev.app/Contents/Frameworks"
libraries=()
for framework in "$embedded"/OMS*.framework; do
    name=$(basename "$framework" .framework)
    libraries+=(-framework "$name")
done
xcrun swiftc -parse-as-library -target "$architecture-apple-macos15.0" -I "$products" -F "$products" \
    -F "$products/PackageFrameworks" "${libraries[@]}" -Xlinker -rpath -Xlinker "$embedded" \
    -Xlinker -rpath -Xlinker "$products" -Xlinker -filelist -Xlinker "$work/objects" \
    Scripts/tests/CaptureDeliveryChecks.swift -o "$work/check"
for bundle in "$products"/OhMyShotKit_*.bundle "$products"/OhMyShotRuntime_*.bundle "$products"/KeyboardShortcuts_*.bundle; do
    ln -s "$bundle" "$work/"
done
"$work/check"
