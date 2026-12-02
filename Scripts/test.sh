#!/bin/sh
# Runs the OhMyShotKit and OhMyShotVLM package tests, then the app-hosted Quick Access focus suite. The hosted suite
# needs XcodeGen, Xcode, and a logged-in macOS WindowServer session; it uses a test-only regular AppKit app and never
# launches OhMyShot or its CompositionRoot. The packages need a Mac, not a virtual one: on GitHub's macOS runners
# (2026-11-05) Vision's text recognition, Live Text, and a studio export's colors failed, and the recording tests hung
# (Docs/release.md, Releasing from CI). The first VLM run compiles MLX Metal kernels too, requiring Xcode's Metal
# Toolchain: xcodebuild -downloadComponent MetalToolchain.
# Usage: Scripts/test.sh [swift test arguments], given to both package tests; the hosted suite always runs unfiltered.
set -eu
cd "$(dirname "$0")/.."

python3 -B -m unittest discover -s Scripts/tests -p 'test_focus_result_validation.py' -v

# The repository can live in a file-provider folder (iCloud Desktop & Documents), which tags existing
# bundles with Finder info that codesign then rejects; clear it from earlier builds first.
for PRODUCTS in Packages/OhMyShotKit/.build/out/Products Packages/OhMyShotVLM/.build/out/Products; do
  if [ -d "$PRODUCTS" ]; then
    find "$PRODUCTS" -maxdepth 2 \( -name '*.xctest' -o -name '*.bundle' \) -exec xattr -cr {} +
  fi
done

swift test --package-path Packages/OhMyShotKit "$@"
swift test --package-path Packages/OhMyShotVLM "$@"

Scripts/bootstrap.sh
python3 Scripts/run_focus_tests.py
