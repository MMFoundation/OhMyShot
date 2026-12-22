"""Derive the Intel XcodeGen spec without downloading or compiling MLX."""
import json
from pathlib import Path
import subprocess


def intel_project(spec):
    spec['name'] = 'OhMyShotIntel'
    spec['options']['postGenCommand'] += ' OhMyShotIntel.xcodeproj'
    del spec['packages']['OhMyShotVLM']
    targets = spec['targets']
    reader = targets['TextReader']
    reader['dependencies'] = [dep for dep in reader['dependencies'] if dep.get('package') != 'OhMyShotVLM']
    app = targets['OhMyShot']
    app['postBuildScripts'] = [step for step in app['postBuildScripts'] if step['name'] != "Pack MLX's Metal library"]
    for target in targets.values():
        target.setdefault('settings', {}).setdefault('base', {}).update(ARCHS='x86_64', ONLY_ACTIVE_ARCH='NO')
    # The distribution feed contains Apple silicon builds only.
    app['settings']['base']['OMS_UPDATE_FEED_URL'] = ''
    return spec


if __name__ == '__main__':
    source = subprocess.check_output(['xcodegen', 'dump', '--type', 'json', '--no-env'])
    Path('build/Intel/project.json').write_text(json.dumps(intel_project(json.loads(source)), indent=2))
