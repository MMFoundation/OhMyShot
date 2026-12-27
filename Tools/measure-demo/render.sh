#!/bin/zsh
# Render the real measurement overlay over public synthetic pixels. No app window is shown.
set -eu
if (( $# > 2 )); then
    print -u2 'Usage: Tools/measure-demo/render.sh [DEBUG_PRODUCTS_DIRECTORY] [OUTPUT_DIRECTORY]'
    exit 2
fi
DEMO_TOOL_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
DEMO_REPO_ROOT=$(cd -- "$DEMO_TOOL_DIR/../.." && pwd)
DEMO_PRODUCTS=${1:-"$DEMO_REPO_ROOT/Packages/OhMyShotKit/.build/out/Products/Debug"}
DEMO_OUTPUT=${2:-"$DEMO_REPO_ROOT/build/measure-demo"}
DEMO_ARCH=$(uname -m)
DEMO_PRODUCTS=${DEMO_PRODUCTS:A}
# Xcode's package build archives Capture and its static dependencies together. The
# app build leaves separate objects and puts dynamic products in PackageFrameworks.
DEMO_INPUTS=(OMSCapture.o OMSCore.o OMSDesign.o)
if [[ -f "$DEMO_PRODUCTS/libOMSCapture.a" ]]; then
    DEMO_INPUTS=(libOMSCapture.a)
fi
for DEMO_LIBRARY in OMSRuntime OMSProcessSupport OMSPixels; do
    if [[ -d "$DEMO_PRODUCTS/PackageFrameworks/$DEMO_LIBRARY.framework" ]]; then
        DEMO_INPUTS+=("PackageFrameworks/$DEMO_LIBRARY.framework/$DEMO_LIBRARY")
    else
        DEMO_INPUTS+=("lib$DEMO_LIBRARY.dylib")
    fi
done
for DEMO_PRODUCT in "${DEMO_INPUTS[@]}" OMSCapture.swiftmodule OhMyShotKit_OMSCapture.bundle OhMyShotKit_OMSCore.bundle; do
    if [[ ! -e "$DEMO_PRODUCTS/$DEMO_PRODUCT" ]]; then
        print -u2 "Missing $DEMO_PRODUCT in $DEMO_PRODUCTS. Build the Debug package products first."
        exit 2
    fi
done
DEMO_LINK=()
for DEMO_INPUT in "${DEMO_INPUTS[@]}"; do
    DEMO_LINK+=(-Xlinker "$DEMO_PRODUCTS/$DEMO_INPUT")
done
mkdir -p "$DEMO_OUTPUT"
xcrun swiftc -parse-as-library -target "$DEMO_ARCH-apple-macos15.0" -I "$DEMO_PRODUCTS" \
    -Xlinker -rpath -Xlinker "$DEMO_PRODUCTS/PackageFrameworks" \
    -Xlinker -rpath -Xlinker "$DEMO_PRODUCTS" "${DEMO_LINK[@]}" \
    "$DEMO_TOOL_DIR/render.swift" -o "$DEMO_OUTPUT/render-measure-demo"
PACKAGE_RESOURCE_BUNDLE_PATH="$DEMO_PRODUCTS" "$DEMO_OUTPUT/render-measure-demo" "$DEMO_OUTPUT" > "$DEMO_OUTPUT/render.log"
(
    cd -- "$DEMO_PRODUCTS"
    /usr/bin/shasum -a 256 "${DEMO_INPUTS[@]}"
) > "$DEMO_OUTPUT/build-input-sha256.txt"
print "Rendered $DEMO_OUTPUT/measurement-snapping.gif"
