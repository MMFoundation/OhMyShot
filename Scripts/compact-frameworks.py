"""Omit Swift import files from OhMyShot's embedded private frameworks after linking."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PRODUCT = ROOT / 'build/Build/Products/Release/OhMyShot.app'
MODULE_FILES = ('.swiftmodule', '.swiftdoc', '.swiftsourceinfo', '.swiftinterface', '.abi.json', '.modulemap')


def installed_size(app):
    """Logical file bytes in the whole app, counting framework version links only once."""
    return sum(item.stat().st_size for item in app.rglob('*') if not item.is_symlink() and item.is_file())


def trim(app):
    """Only touch the app's embedded copies. Xcode needs the originals to compile clients."""
    frameworks = app / 'Contents/Frameworks'
    if app.is_symlink() or frameworks.resolve() != app.resolve() / 'Contents/Frameworks':
        raise ValueError('Expected an embedded Frameworks directory inside the application')
    changed = []
    for framework in sorted(frameworks.glob('OMS*.framework')):
        if framework.is_symlink() or framework.resolve().parent != frameworks.resolve():
            raise ValueError(f'Unexpected framework link: {framework}')
        modules = framework / 'Versions/A/Modules'
        link = framework / 'Modules'
        if modules.resolve() != framework.resolve() / 'Versions/A/Modules':
            raise ValueError(f'Unexpected module path: {modules}')
        if not modules.is_dir():
            continue
        if link.is_symlink() and link.resolve() != modules.resolve():
            raise ValueError(f'Unexpected module link: {link}')
        for item in modules.rglob('*'):
            if item.is_symlink() or not (item.is_dir() or item.name.endswith(MODULE_FILES)):
                raise ValueError(f'Unexpected file in Swift modules: {item}')
        changed.append(framework)
    # Validate every path before modifying the first framework.
    for framework in changed:
        link = framework / 'Modules'
        if link.is_symlink():
            link.unlink()
        shutil.rmtree(framework / 'Versions/A/Modules')
    return changed


def local_identity(app, directory):
    # Use the exact certificate Xcode selected, including on a Mac with several development teams.
    prefix = directory / 'cert'
    result = subprocess.run(['codesign', '-d', '--verbose=2', f'--extract-certificates={prefix}', app],
                            capture_output=True, text=True, check=True)
    if 'Signature=adhoc' in result.stderr:
        return '-'
    return hashlib.sha1((directory / 'cert0').read_bytes()).hexdigest()


def compact_build(product):
    """For build-only, preserve Xcode's local signature and leave the original intact on failure."""
    if not product.is_dir() or product.is_symlink():
        raise ValueError('Expected a local application build')
    with tempfile.TemporaryDirectory(dir=product.parent, prefix='compact-') as directory:
        directory = Path(directory)
        app = directory / product.name
        subprocess.run(['ditto', product, app], check=True)
        changed = trim(app)
        if not changed:
            subprocess.run(['codesign', '--verify', '--deep', '--strict', product], check=True)
            return
        identity = local_identity(product, directory)
        for component in [*changed, app]:
            subprocess.run(['codesign', '--force', '--sign', identity, '--timestamp=none',
                            '--preserve-metadata=identifier,requirements,entitlements,flags,runtime',
                            component], check=True)
        subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
        original = directory / 'original.app'
        product.rename(original)
        try:
            app.rename(product)
        except OSError:
            original.rename(product)
            raise


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--local-build', action='store_true')
    mode.add_argument('--staged', type=Path, help='The release copy, immediately before distribution signing')
    args = parser.parse_args()
    if args.local_build:
        compact_build(PRODUCT)
        size = installed_size(PRODUCT)
        print(f'Local application size {size:,} bytes ({size / 1_000_000:.2f} MB, excluding symlinks).')
    else:
        if args.staged.name != PRODUCT.name or not args.staged.resolve().is_relative_to(ROOT / 'build/release'):
            parser.error('expected a staged OhMyShot.app under build/release')
        trim(args.staged)
