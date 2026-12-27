#!/bin/sh
# fetch.sh REPO DEST [REVISION]: resume and verify one Hub snapshot, then publish its REVISION.
set -eu
exec "${PY:-python3}" -I "$(dirname "$0")/model_sources.py" "$@"
