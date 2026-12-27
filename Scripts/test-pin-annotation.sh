#!/bin/bash
# Reproduce #162 with Release optimizations. The app's pin actions live outside OhMyShotKit.
set -euo pipefail
cd -P "$(dirname "$0")/.."
if [[ "${1:-}" != --no-build ]]; then Scripts/build.sh Release; fi

products="$PWD/build/Build/Products/Release"
objects="$PWD/build/Build/Intermediates.noindex/OhMyShot.build/Release/OhMyShot.build/Objects-normal/arm64"
work=$(mktemp -d "${TMPDIR:-/tmp}/ohmyshot-annotation.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Replace only the app entry point. Release uses whole-module optimization, so a Debug
# @testable import would miss the faulty async cleanup in addToEditor.
grep -v '/OhMyShotApp.swift$' "$objects/OhMyShot.SwiftFileList" > "$work/sources"
grep '/Products/Release/.*\.o$' "$objects/OhMyShot.LinkFileList" > "$work/packages"
embedded="$products/OhMyShot.app/Contents/Frameworks"
libraries=()
for framework in "$embedded"/OMS*.framework; do
    libraries+=(-framework "$(basename "$framework" .framework)")
done
xcrun swiftc -parse-as-library -module-name OhMyShot -target arm64-apple-macos15.0 \
    -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature MemberImportVisibility \
    -Osize -whole-module-optimization -lto=llvm-full -num-threads 8 \
    -I "$products" -F "$products" -F "$products/PackageFrameworks" "${libraries[@]}" -framework Sparkle \
    -Xlinker -rpath -Xlinker "$embedded" -Xlinker -dead_strip -Xlinker -filelist -Xlinker "$work/packages" \
    @"$work/sources" Scripts/tests/PinAnnotationChecks.swift -o "$work/check"
for bundle in "$embedded"/../Resources/*.bundle; do ln -s "$bundle" "$work/"; done

for source in clipboard file capture share clipboard-data clipboard-file; do
    mkdir "$work/$source"
    HOME="$work/$source" CFFIXED_USER_HOME="$work/$source" "$work/check" "$source"
done
