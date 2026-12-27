"""Generate a camera source build, or prepare and verify the embedded Developer ID release camera."""
import argparse
from copy import deepcopy
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile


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


def info(path):
    return plistlib.loads((path / 'Contents/Info.plist').read_bytes())


def camera_path(app, identifier):
    return app / 'Contents/Library/SystemExtensions' / (identifier + '.camera.systemextension')


def distribution_profile(profile, host_id, identity):
    decoded = subprocess.check_output(['security', 'cms', '-D', '-i', str(profile)])
    return validate_profile(plistlib.loads(decoded), host_id, identity, datetime.now(timezone.utc))


def validate_profile(profile, host_id, identity, now):
    team = 'DT6YQU64FF'
    entitlements = profile.get('Entitlements', {})
    if host_id != 'io.github.fzlzjerry.ohmyshot' or profile.get('TeamIdentifier') != [team] or (
            entitlements.get('com.apple.application-identifier') != team + '.' + host_id or
            entitlements.get('com.apple.developer.team-identifier') != team):
        raise ValueError('Developer ID profile does not match the release team and application')
    if ('OSX' not in profile.get('Platform', []) or profile.get('ProvisionsAllDevices') is not True or
            profile.get('ProvisionedDevices') or entitlements.get('com.apple.security.get-task-allow') or
            entitlements.get('com.apple.developer.system-extension.install') is not True):
        raise ValueError('The host requires a Developer ID profile allowing System Extension installation')
    if profile['ExpirationDate'].replace(tzinfo=timezone.utc) <= now:
        raise ValueError('The camera host profile has expired')
    # security find-identity identifies a signing identity by the SHA-1 fingerprint of its public certificate.
    if not any(hashlib.sha1(cert).hexdigest() == identity.lower() for cert in profile['DeveloperCertificates']):
        raise ValueError('The camera host profile does not cover this signing certificate')
    return team


def release_entitlements(target, identifier, team):
    template = Path(__file__).resolve().parents[1] / 'Config' / (target + '.entitlements')
    values = plistlib.loads(template.read_bytes())
    key = 'com.apple.security.application-groups'
    values[key] = [s.replace('$(TeamIdentifierPrefix)', team + '.').replace('$(PRODUCT_BUNDLE_IDENTIFIER)', identifier)
                   for s in values[key]]
    if target == 'CameraHost':
        values['com.apple.application-identifier'] = team + '.' + identifier
        values['com.apple.developer.team-identifier'] = team
    return values


def validate_pair(host, extension):
    host_id = host['CFBundleIdentifier']
    if (extension.get('CFBundleIdentifier') != host_id + '.camera' or extension.get('OMSHostBundleIdentifier') != host_id or
            extension.get('CFBundlePackageType') != 'SYSX' or not extension.get('NSSystemExtensionUsageDescription')):
        raise ValueError('Invalid camera extension identity, package type or usage description')
    for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
        if not host.get(key) or extension.get(key) != host[key]:
            raise ValueError(f'Host and camera disagree on {key}')


def stage_camera(app, extension, profile, identity, output):
    host, camera = info(app), info(extension)
    validate_pair(host, camera)
    host_id = host['CFBundleIdentifier']
    team = distribution_profile(profile, host_id, identity)
    target = camera_path(app, host_id)
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(extension, target, symlinks=True)
    # A standalone check build has no team prefix. Resolve the Xcode substitution before signing.
    camera['CMIOExtension']['CMIOExtensionMachServiceName'] = team + '.' + host_id + '.camera'
    (target / 'Contents/Info.plist').write_bytes(plistlib.dumps(camera))
    shutil.copyfile(profile, app / 'Contents/embedded.provisionprofile')
    for name, identifier in [('CameraHost', host_id), ('CameraExtension', host_id + '.camera')]:
        (output / (name + '.plist')).write_bytes(plistlib.dumps(release_entitlements(name, identifier, team)))


def signed_team(path):
    # Xcode only writes the team entitlement for profiled targets. The signature has it for both.
    details = subprocess.check_output(['codesign', '--display', '--verbose=2', str(path)], stderr=subprocess.STDOUT)
    team = next((line[15:] for line in details.decode().splitlines() if line.startswith('TeamIdentifier=')), '')
    if not team or team == 'not set':
        raise ValueError('Missing signing team on ' + path.name)
    return team


def verify_signed_host(app, distribution=False):
    def entitlements(path):
        return plistlib.loads(subprocess.check_output(['codesign', '--display', '--entitlements', '-', '--xml', str(path)]))

    host_id = info(app)['CFBundleIdentifier']
    ext_id = host_id + '.camera'
    extension = camera_path(app, host_id)
    if not extension.is_dir():
        raise ValueError('The virtual camera extension is missing from the application')
    host = entitlements(app)
    camera = entitlements(extension)
    team = signed_team(app)
    if team != signed_team(extension):
        raise ValueError('Sign both targets with the same Apple developer team')
    if not host.get('com.apple.developer.system-extension.install') or not camera.get('com.apple.security.app-sandbox'):
        raise ValueError('The host needs System Extension installation and the camera needs App Sandbox')
    group = team + '.' + ext_id
    if not all(group in signed.get('com.apple.security.application-groups', []) for signed in (host, camera)):
        raise ValueError('Both targets need the camera app group')
    if info(extension)['CMIOExtension']['CMIOExtensionMachServiceName'] != group:
        raise ValueError('Camera service name and app group do not match')
    if distribution:
        validate_pair(info(app), info(extension))
        if host != release_entitlements('CameraHost', host_id, team) or camera != release_entitlements('CameraExtension', ext_id, team):
            raise ValueError('The released camera or host has unexpected entitlements')
        with tempfile.TemporaryDirectory() as temp:
            prefix = str(Path(temp) / 'signing-cert')
            subprocess.run(['codesign', '--display', '--extract-certificates=' + prefix, str(app)], check=True)
            fingerprint = hashlib.sha1(Path(prefix + '0').read_bytes()).hexdigest()
        if distribution_profile(app / 'Contents/embedded.provisionprofile', host_id, fingerprint) != team:
            raise ValueError('Release team does not match the provisioning profile')
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        print('Verified the camera system extension, signing team, shared group and Developer ID profile.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--configuration', choices=('Debug', 'Release'), default='Debug')
    parser.add_argument('--check', action='store_true', help='Generate the standalone extension build only')
    parser.add_argument('--verify', type=Path, metavar='APP', help='Validate the signed host and extension')
    parser.add_argument('--distribution', action='store_true', help='Verify the released pair against the embedded profile')
    parser.add_argument('--stage-release', type=Path, metavar='APP', help='Embed the release camera before signing')
    parser.add_argument('--extension', type=Path)
    parser.add_argument('--profile', type=Path)
    parser.add_argument('--identity')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    if args.stage_release:
        if not all((args.extension, args.profile, args.identity, args.output)):
            parser.error('Staging requires --extension, --profile, --identity and --output')
        stage_camera(args.stage_release, args.extension, args.profile, args.identity, args.output)
        raise SystemExit()
    if args.verify:
        verify_signed_host(args.verify, args.distribution)
        raise SystemExit()
    source = subprocess.check_output(['xcodegen', 'dump', '--type', 'json', '--no-env'])
    project = camera_project(json.loads(source), args.check, args.configuration)
    path = Path('build/Camera') / ('check.json' if args.check else 'project.json')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(project, indent=2))
