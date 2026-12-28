#!/bin/bash
# Full local streaming acceptance. All pictures, samples, credentials and receivers are synthetic.
# Run on a media-capable Mac with both VideoToolbox modes, FFmpeg (libx264), FFprobe and OpenSSL 3.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$*" in
    ""|--no-build) ;;
    *) echo "Usage: Scripts/test-live-production.sh [--no-build]" >&2; exit 2 ;;
esac
for tool in swift ffmpeg ffprobe openssl; do
    if ! command -v "$tool" >/dev/null; then
        echo "Missing $tool. See Docs/recording-roadmap.md." >&2
        exit 1
    fi
done
export OMSLIVE_TEST_INTEROP=1
export OMSLIVE_TEST_ENCODER_STRESS=1
# Serialize resource-heavy fixtures so the stress test cannot starve the timing tests.
for configuration in debug release; do
    swift test --package-path Packages/OhMyShotLive --disable-automatic-resolution \
        --jobs 2 --no-parallel -c "$configuration"
done
swift test --package-path Packages/OhMyShotKit --jobs 2 \
    --filter 'StreamMenuTests|CaptureLauncherTests|ReplayUITests|LauncherCommandRegressionTests|LauncherLayoutValidationTests'
Scripts/test-capture-delivery.sh --live-production "$@"
