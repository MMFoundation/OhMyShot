"""Measure cold, background Vision preparation with a disposable Release app and home on macOS."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
RELEASE = ROOT / 'build/Build/Products/Release/OhMyShot.app'


def make_copy(folder):
    # A new identity also gives Core ML its own cache. Never remove a user's models to force a cold run.
    app = folder / 'OhMyShot Measure.app'
    shutil.copytree(RELEASE, app, symlinks=True, ignore=shutil.ignore_patterns('PlugIns'))
    plist = app / 'Contents/Info.plist'
    fields = plistlib.loads(plist.read_bytes())
    domain = 'local.ohmyshot.measure.' + uuid.uuid4().hex
    for key in ('SUFeedURL', 'CFBundleURLTypes', 'NSServices', 'CFBundleDocumentTypes',
                'UTExportedTypeDeclarations', 'UTImportedTypeDeclarations'):
        fields.pop(key, None)
    fields.update(CFBundleIdentifier=domain, CFBundleName='OhMyShot Measure',
                  CFBundleDisplayName='OhMyShot Measure', SUEnableAutomaticChecks=False)
    plist.write_bytes(plistlib.dumps(fields))
    subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', app], check=True)
    subprocess.run(['codesign', '--verify', app], check=True)
    return app / 'Contents/MacOS' / fields['CFBundleExecutable'], domain


def running_children(pid):
    result = subprocess.run(['pgrep', '-P', str(pid)], text=True, capture_output=True, check=False)
    if result.returncode not in (0, 1):
        raise RuntimeError('Could not inspect the measurement process')
    return {int(child) for child in result.stdout.split()}


def sample(folder):
    binary, domain = make_copy(folder)
    home = folder / 'home'
    home.mkdir()
    cache = home / 'Library/Caches' / domain
    marker = cache / 'Compiled Text Models'
    build = subprocess.check_output(['sw_vers', '-buildVersion'], text=True).strip()
    # Tell the new profile that all default shortcuts have already been offered.
    source = (ROOT / 'Packages/OhMyShotKit/Sources/OMSUI/Hotkeys/HotkeyCenter.swift').read_text()
    shortcut_enum = source.split('public enum CaptureShortcut:', 1)[1].split('public var name:', 1)[0]
    shortcuts = re.findall(r'^    case (\w+)', shortcut_enum, re.MULTILINE)
    if 'captureArea' not in shortcuts:
        raise RuntimeError('Could not identify the default shortcuts')
    arguments = [binary, '-installedDefaultShortcuts', '(' + ','.join(shortcuts) + ')',
                 '-sendsUsageData', 'NO', '-mcpEnabled', 'NO', '-replayEnabled', 'NO', '-hidesDesktopIcons', 'NO']
    started = time.monotonic()
    process = subprocess.Popen(arguments, env={**os.environ, 'CFFIXED_USER_HOME': str(home), 'HOME': str(home)},
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    try:
        children = set()
        while not marker.exists():
            if process.poll() is not None or time.monotonic() - started > 150:
                raise RuntimeError('Vision did not report a complete warmup')
            children.update(running_children(process.pid))
            time.sleep(0.5)
        elapsed = time.monotonic() - started
        if marker.read_text().strip() != build or not (cache / 'com.apple.e5rt.e5bundlecache' / build).is_dir():
            raise RuntimeError('Cannot confirm a compiled cache for this build')
        # Use the same launch offset across runs, with ten seconds to settle even on a slower Mac.
        time.sleep(max(10, 82 - elapsed))
        if process.poll() is not None or running_children(process.pid):
            raise RuntimeError('The app quit or a child is still running')
        measurement = subprocess.check_output(
            [ROOT / 'Scripts/power-sample.sh', '--memory-only', '--pid', str(process.pid), '--json'], text=True)
        return dict(seconds_to_cache=round(elapsed, 2), seconds_to_sample=round(time.monotonic() - started, 2),
                    observed_children=len(children), footprint=json.loads(measurement)['footprint'])
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=10)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runs', type=int, default=3)
    args = parser.parse_args()
    if args.runs < 1 or not RELEASE.exists():
        parser.error('Build with Scripts/release.sh --build-only and specify one or more runs')
    for _ in range(args.runs):
        with tempfile.TemporaryDirectory(prefix='ohmyshot-vision-') as temp:
            print(json.dumps(sample(Path(temp))), flush=True)
