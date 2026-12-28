#!/bin/bash
# The application target is not part of the package's unit-test graph. Exercise its real
# delivery path with a synthetic frame and a private pasteboard on either architecture.
set -euo pipefail
cd "$(dirname "$0")/.."
architecture=arm64
project=OhMyShot
build="$PWD/build/Build"
builder=Scripts/build.sh
check=Scripts/tests/CaptureDeliveryChecks.swift
buildFirst=true
for option in "$@"; do
    case "$option" in
        --intel)
            architecture=x86_64
            project=OhMyShotIntel
            build="$PWD/build/Intel/Build"
            builder=Scripts/build-intel.sh
            ;;
        --live-production) check=Scripts/tests/LiveProductionChecks.swift ;;
        --recording) check=Scripts/tests/RecordingCoordinatorChecks.swift ;;
        --files) check=Scripts/tests/ScreenshotFilesChecks.swift ;;
        --pdf-reading) check=Scripts/tests/PDFReadingChecks.swift ;;
        --upload) check=Scripts/tests/UploadCoordinatorChecks.swift ;;
        --debug-capture) check=Scripts/tests/DebugCaptureChecks.swift ;;
        --debug-overlay) check=Scripts/tests/DebugOverlayChecks.swift ;;
        --debug-tools) check=Scripts/tests/DebugToolsChecks.swift ;;
        --debug-scrolling) check=Scripts/tests/DebugScrollingChecks.swift ;;
        --text) check=Scripts/tests/TextCaptureChecks.swift ;;
        --capture-routing) check=Scripts/tests/CaptureRoutingChecks.swift ;;
        --updates) check=Scripts/tests/UpdateFlowChecks.swift ;;
        --capture-settings) check=Scripts/tests/CaptureSettingsChecks.swift ;;
        --no-build) buildFirst=false ;;
        *) echo "Usage: $0 [--intel] [--live-production|--recording|--files|--pdf-reading|--upload|--debug-capture|--debug-overlay|--debug-tools|--debug-scrolling|--text|--capture-routing|--capture-settings|--updates] [--no-build]" >&2; exit 2 ;;
    esac
done
if "$buildFirst"; then "$builder" Debug; fi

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
    "$check" -o "$work/check"
for bundle in "$products"/OhMyShotKit_*.bundle "$products"/OhMyShotRuntime_*.bundle "$products"/KeyboardShortcuts_*.bundle; do
    ln -s "$bundle" "$work/"
done
mkdir "$work/home"
if [ "$check" = Scripts/tests/UpdateFlowChecks.swift ]; then
    export OMS_TEST_ICON="$products/OhMyShot Dev.app/Contents/Resources/AppIcon.icns"
    export OMS_TEST_SIGN_UPDATE="$(dirname "$build")/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
fi
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$work/check"
