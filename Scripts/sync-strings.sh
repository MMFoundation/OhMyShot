#!/bin/sh
# Brings every string catalog up to date with the source: adds the strings the code uses that a catalog lacks,
# and marks the ones it no longer uses stale. Translations already there are kept.
#
# The compiler writes the strings each file uses (.stringsdata) as it builds, so this builds first; pass
# --no-build to sync from the last build. Xcode does the same when it builds in the IDE; this is for the
# command line and for checking that nothing is missing (Scripts/l10n.py check).
set -eu
cd "$(dirname "$0")/.."

if [ "${1:-}" != "--no-build" ]; then
  Scripts/build.sh >/dev/null
fi

INTERMEDIATES=build/Build/Intermediates.noindex

# sync <catalog> <one or more directories holding build intermediates>
sync() {
  catalog=$1
  shift
  # Studio's timeline and its renderer use the same catalog. Supply both sets
  # together so syncing one target never marks the other target's strings stale.
  files=""
  for target_dir in "$@"; do
    objects="$INTERMEDIATES/$target_dir/Objects-normal"
    if [ ! -d "$objects" ]; then
      echo "No build intermediates in $objects; build first." >&2
      exit 1
    fi
    files="$files $(find "$objects" -name '*.stringsdata' | sort)"
  done
  set --
  for file in $files; do
    set -- "$@" --stringsdata "$file"
  done
  xcrun xcstringstool sync "$catalog" "$@"
  echo "Synced $catalog"
}

sync App/Localizable.xcstrings OhMyShot.build/Debug/OhMyShot.build
sync Extensions/Share/Localizable.xcstrings OhMyShot.build/Debug/ShareExtension.build
for target in OMSCore OMSCapture OMSUI OMSAnnotate; do
  sync "Packages/OhMyShotKit/Sources/$target/Resources/Localizable.xcstrings" "OhMyShotKit.build/Debug/$target-t.build"
done
sync "Packages/OhMyShotKit/Sources/OMSStudio/Resources/Localizable.xcstrings" \
  "OhMyShotRuntime.build/Debug/OMSStudio-t.build" "OhMyShotKit.build/Debug/OMSStudioUI-t.build"
