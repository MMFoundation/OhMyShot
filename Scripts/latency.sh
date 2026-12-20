#!/bin/sh
# Scripts/latency.sh <probe name> [window, default 10m] [subsystem, default Dev] [--pid 123] [--minimum 50] [--json]
# Scripts/latency.sh hotkey.area.frozen 10m io.github.fzlzjerry.ohmyshot --minimum 50
# Scripts/latency.sh overlay.visible
set -eu
exec python3 -I "$(dirname "$0")/performance.py" latency "$@"
