#!/bin/sh
# Runs OhMyShotKit, OhMyShotLive and OhMyShotVLM. A built app also enables the numerical GPU test.
# Standalone builds require Xcode's Metal Toolchain. On GitHub's macOS runners (2026-11-05)
# Vision's text recognition, Live Text, and a studio export's
# colors failed, and the recording tests hung (Docs/release.md, Releasing from CI).
# Usage: Scripts/test.sh [swift test arguments], given to all three packages.
# Run optimized product tests with -c release. To exercise the synthetic display and input
# fixtures with optimizations too, use -c release -Xswiftc -DDEBUG on the test command.
set -eu
cd "$(dirname "$0")/.."

# The repository can live in a file-provider folder (iCloud Desktop & Documents), which tags existing
# bundles with Finder info that codesign then rejects; clear it from earlier builds first.
for PRODUCTS in Packages/OhMyShotKit/.build/out/Products Packages/OhMyShotLive/.build/out/Products Packages/OhMyShotVLM/.build/out/Products; do
  if [ -d "$PRODUCTS" ]; then
    find "$PRODUCTS" -maxdepth 2 -type d \( -name '*.xctest' -o -name '*.bundle' \) -exec /usr/bin/xattr -crs {} +
  fi
done

swift test --package-path Packages/OhMyShotKit "$@"
swift test --package-path Packages/OhMyShotLive "$@"
# Reuse the app's actual archive when available. Swift Build would otherwise
# compile a second, unused Metal bundle for the test runner.
if [ -z "${OMS_TEST_METALLIB:-}" ]; then
  for app in "build/Build/Products/Release/OhMyShot.app" "build/Build/Products/Debug/OhMyShot Dev.app"; do
    archive="$PWD/$app/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib.lzma"
    if [ -s "$archive" ]; then
      export OMS_TEST_METALLIB="$archive"
      break
    fi
  done
fi

if [ -n "${OMS_TEST_METALLIB:-}" ]; then
  python3 -I Scripts/pack-mlx-kernels.py --prepare
  OMS_TEST_USE_APP_MLX=1 swift test --package-path Packages/OhMyShotVLM --disable-automatic-resolution "$@"
else
  swift test --package-path Packages/OhMyShotVLM "$@"
fi
