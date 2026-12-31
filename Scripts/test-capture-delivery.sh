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
        --interface) check=Scripts/tests/InterfaceChecks.swift ;;
        --no-build) buildFirst=false ;;
        *) echo "Usage: $0 [--intel] [--live-production|--recording|--files|--pdf-reading|--upload|--debug-capture|--debug-overlay|--debug-tools|--debug-scrolling|--text|--capture-routing|--capture-settings|--updates|--interface] [--no-build]" >&2; exit 2 ;;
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
sources=("$check")
if [[ "$check" == Scripts/tests/ScreenshotFilesChecks.swift ]]; then
    sources+=(Scripts/tests/EditorSaveChecks.swift Scripts/tests/HistoryFinderChecks.swift)
fi
xcrun swiftc -parse-as-library -target "$architecture-apple-macos15.0" -I "$products" -F "$products" \
    -F "$products/PackageFrameworks" "${libraries[@]}" -Xlinker -rpath -Xlinker "$embedded" \
    -Xlinker -rpath -Xlinker "$products" -Xlinker -filelist -Xlinker "$work/objects" \
    "${sources[@]}" -o "$work/check"
for bundle in "$products"/OhMyShotKit_*.bundle "$products"/OhMyShotRuntime_*.bundle "$products"/KeyboardShortcuts_*.bundle; do
    ln -s "$bundle" "$work/"
done
mkdir "$work/home"

cleanup_interface_preferences() {
    local domain=$1 plist=$2
    /usr/bin/defaults delete "$domain" >/dev/null 2>&1 || true
    # Some versions of cfprefsd leave a file with an empty dictionary.
    if [[ -f "$plist" && ! -L "$plist" ]] && [[ "$(/usr/bin/plutil -convert json -o - "$plist" 2>/dev/null)" == '{}' ]]; then
        rm -f "$plist"
    fi
}

if [ "$check" = Scripts/tests/InterfaceChecks.swift ]; then
    # Isolate defaults in every process, including the release shortcut assignments.
    # Let both the app and package bundles resolve the same preferred language.
    resources="$products/OhMyShot Dev.app/Contents/Resources"
    OMS_INTERFACE_VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$resources/../Info.plist")
    export OMS_INTERFACE_VERSION
    for item in "$resources"/*.lproj "$resources/AppIcon.icns" "$resources/CHANGELOG.md" "$resources"/ReleaseNotes-*.md; do
        if [ -e "$item" ]; then ln -s "$item" "$work/"; fi
    done
    for language in en zh-Hans zh-Hant ja es fr; do
        for appearance in light dark; do
            home="$work/home/$language-$appearance"
            mkdir "$home"
            # cfprefsd can still use the command-line tool's real preferences domain
            # across disposable homes. Scope the executable and cleanup to this run.
            (
                domain="OMSInterface-$(/usr/bin/uuidgen)"
                plist="$HOME/Library/Preferences/$domain.plist"
                if [[ -e "$plist" || -L "$plist" ]] || /usr/bin/defaults read "$domain" >/dev/null 2>&1; then exit 1; fi
                trap 'cleanup_interface_preferences "$domain" "$plist"' EXIT
                ln "$work/check" "$work/$domain"
                HOME="$home" CFFIXED_USER_HOME="$home" OMS_INTERFACE_APPEARANCE="$appearance" \
                    "$work/$domain" -AppleLanguages "($language)" | tee "$home/check.log"
                # A command-line app can leave its main run loop with status 0 before the final assertion.
                grep -q '^Interface checks passed:' "$home/check.log"
            )
        done
    done
    exit 0
fi
if [ "$check" = Scripts/tests/UpdateFlowChecks.swift ]; then
    export OMS_TEST_ICON="$products/OhMyShot Dev.app/Contents/Resources/AppIcon.icns"
    OMS_TEST_SIGN_UPDATE="$(dirname "$build")/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
    export OMS_TEST_SIGN_UPDATE
fi
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$work/check"
