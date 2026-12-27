"""Derive an opt-in XcodeGen project for the CMIO camera, leaving the ordinary app unchanged."""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import plistlib
import subprocess


def camera_project(original, check=False, configuration='Debug'):
    spec = deepcopy(original)
    spec['name'] = 'OhMyShotCameraCheck' if check else 'OhMyShotCamera'
    # Xcode can resolve the embed reference with Debug's PRODUCT_NAME even in a Release build.
    # Select a single system-extension filename when generating the opt-in project.
    suffix = '.dev' if configuration == 'Debug' else ''
    host_id = '$(OMS_BUNDLE_ID_PREFIX).ohmyshot' + suffix
    extension = {
        'type': 'system-extension',
        'platform': 'macOS',
        'settings': {'base': {'OMS_HOST_BUNDLE_IDENTIFIER': host_id}},
        'configFiles': {name: f'Config/CameraExtension-{name}.xcconfig' for name in ('Debug', 'Release')},
        'sources': [
            {'path': 'Extensions/Camera'},
            {'path': 'Packages/OhMyShotLive/Sources/OMSLive/Camera/Shared'},
        ],
    }
    extension_scheme = {'build': {'targets': {'CameraExtension': 'all'}}}
    if check:
        # This project needs no other packages, provisioning profile, developer team, or account.
        spec['options'].pop('postGenCommand', None)
        spec['packages'] = {}
        spec['schemes'] = {'CameraExtension': extension_scheme}
        spec['targets'] = {'CameraExtension': extension}
        return spec

    spec['options']['postGenCommand'] += ' OhMyShotCamera.xcodeproj'
    spec['targets']['CameraExtension'] = extension
    spec['schemes']['CameraExtension'] = extension_scheme
    host = spec['targets']['OhMyShot']
    settings = host.setdefault('settings', {}).setdefault('base', {})
    settings['CODE_SIGN_ENTITLEMENTS'] = 'Config/CameraHost.entitlements'
    # A normal release update would remove the host's ability to manage its installed extension.
    settings['OMS_UPDATE_FEED_URL'] = ''
    host['dependencies'].append({'target': 'CameraExtension', 'embed': True, 'codeSign': True})
    return spec


def verify_signed_host(app):
    def entitlements(path):
        return plistlib.loads(subprocess.check_output(['codesign', '--display', '--entitlements', '-', str(path)]))

    def info(path):
        return plistlib.loads((path / 'Contents/Info.plist').read_bytes())

    host_id = info(app)['CFBundleIdentifier']
    ext_id = host_id + '.camera'
    extension = app / 'Contents/Library/SystemExtensions' / (ext_id + '.systemextension')
    host = entitlements(app)
    camera = entitlements(extension)
    team = host.get('com.apple.developer.team-identifier')
    if not team or team != camera.get('com.apple.developer.team-identifier'):
        raise ValueError('Sign both targets with the same Apple developer team')
    if not host.get('com.apple.developer.system-extension.install') or not camera.get('com.apple.security.app-sandbox'):
        raise ValueError('The host needs System Extension installation and the camera needs App Sandbox')
    group = team + '.' + ext_id
    if not all(group in signed.get('com.apple.security.application-groups', []) for signed in (host, camera)):
        raise ValueError('Both targets need the camera app group')
    if info(extension)['CMIOExtension']['CMIOExtensionMachServiceName'] != group:
        raise ValueError('Camera service name and app group do not match')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--configuration', choices=('Debug', 'Release'), default='Debug')
    parser.add_argument('--check', action='store_true', help='Generate the standalone extension build only')
    parser.add_argument('--verify', type=Path, metavar='APP', help='Validate the signed host and extension')
    args = parser.parse_args()
    if args.verify:
        verify_signed_host(args.verify)
        raise SystemExit()
    source = subprocess.check_output(['xcodegen', 'dump', '--type', 'json', '--no-env'])
    project = camera_project(json.loads(source), args.check, args.configuration)
    path = Path('build/Camera') / ('check.json' if args.check else 'project.json')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(project, indent=2))
