#!/bin/sh
# Sample idle CPU, wakeups and footprint. Defaults to 60 seconds and OhMyShot Dev.
# Scripts/power-sample.sh 60 OhMyShot [--pid 123] [--json]
# Scripts/power-sample.sh --pid 123 --memory-only
set -eu
exec python3 -I "$(dirname "$0")/performance.py" power "$@"
