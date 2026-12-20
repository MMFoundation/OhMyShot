"""Prepare the pinned MLX source package for Xcode and pack Release kernel strings.

Compile the same Metal headers in the IDE and in command-line builds. Only
Release uses the C++ overlay. Never edit a SwiftPM checkout.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VLM = ROOT / 'Packages/OhMyShotVLM'
CACHE = ROOT / 'build/SourcePackages/MLXSource'
CHECKOUT = CACHE / 'checkouts/mlx-swift'
PACKAGE = ROOT / 'Packages/Generated/mlx-swift'
GENERATED = Path('Source/Cmlx/mlx-generated')
SOURCE = PACKAGE / GENERATED
OUTPUT = ROOT / 'build/Generated/MLX'
METAL_PATCH = ROOT / 'Scripts/patches/mlx-swift-0.32.3-metal.patch'
XCODE_PATCH = ROOT / 'Scripts/patches/mlx-swift-0.32.3-xcode.patch'
LITERAL = re.compile(rb'return R"preamble\((.*?)\)preamble";', re.DOTALL)


def compress(source):
    def run(mode, data):
        return subprocess.check_output(['/usr/bin/compression_tool', mode, '-a', 'lzma'], input=data)

    packed = run('-encode', source)
    if run('-decode', packed) != source:
        raise ValueError('MLX kernel source round trip failed')
    return packed


def implementation(packed, size):
    # One lazy initialization for the reader, with a stable, NUL-terminated string
    # for every original accessor. The spare byte catches overlong output.
    numbers = ',\n'.join(','.join(map(str, packed[i:i + 40])) for i in range(0, len(packed), 40))
    return f'''#include <compression.h>
#include <stdexcept>
namespace ohmyshot {{
const char* kernelText() {{
    static const uint8_t archive[] = {{
{numbers}
    }};
    static uint8_t text[{size + 1}];
    static const size_t count = compression_decode_buffer(
        text, sizeof(text), archive, sizeof(archive), nullptr, COMPRESSION_LZMA);
    if (count != {size}) throw std::runtime_error("Invalid MLX kernel source archive");
    return reinterpret_cast<const char*>(text);
}}
}}
'''.encode()


def write_if_changed(path, content):
    if not path.exists() or path.read_bytes() != content:
        path.write_bytes(content)


def mappings(source, target):
    # Xcode standardizes /private/tmp to /tmp (and /private/var to /var).
    # The overlay must cover both spellings of the same physical file.
    paths = [source]
    if source.is_relative_to('/private'):
        short = Path('/') / source.relative_to('/private')
        if short.resolve() == source:
            paths.append(short)
    return [{'type': 'file', 'name': str(path), 'external-contents': str(target)} for path in paths]


def pin(path):
    pins = json.loads(path.read_bytes())['pins']
    return next(p for p in pins if p['identity'] == 'mlx-swift')


def export_tree(checkout, revision, target):
    # Read committed files only, even when SwiftPM reuses a local checkout.
    archive = subprocess.check_output(['git', '-C', checkout, 'archive', '--format=tar', revision])
    target.mkdir(parents=True, exist_ok=True)
    subprocess.run(['tar', '-xf', '-', '-C', target], input=archive, check=True)


def apply_patch(folder, patch):
    result = subprocess.run(['git', 'apply', '--no-index', patch], cwd=folder,
                            stderr=subprocess.PIPE, text=True)
    if result.returncode:
        raise ValueError(f'MLX compatibility check failed for {patch.name}: {result.stderr.strip()}')


def prepare(checkout, revision, destination):
    marker = '.ohmyshot-revision'
    if destination.is_symlink() or (destination.exists() and not (destination / marker).is_file()):
        raise ValueError(f'Refusing to replace an unmanaged package at {destination}')
    # Build a complete tree before touching the copy Xcode is using. Explicitly
    # export the two gitlinks at the revisions recorded by the parent commit.
    with tempfile.TemporaryDirectory() as folder:
        staging = Path(folder)
        export_tree(checkout, revision, staging)
        for module in ('Source/Cmlx/mlx', 'Source/Cmlx/mlx-c'):
            commit = subprocess.check_output(['git', '-C', checkout, 'rev-parse', f'{revision}:{module}'],
                                             text=True).strip()
            export_tree(checkout / module, commit, staging / module)
        apply_patch(staging / GENERATED / 'metal', METAL_PATCH)
        apply_patch(staging, XCODE_PATCH)
        (staging / marker).write_text(revision + '\n')
        # Keep mtimes for identical files so opening Xcode or building again
        # does not invalidate thousands of compilation inputs.
        destination.mkdir(parents=True, exist_ok=True)
        subprocess.run(['rsync', '-rlpc', '--delete', '--exclude=/.swiftpm/', f'{staging}/', destination], check=True)


def prepare_package():
    mlx = pin(VLM / 'Package.resolved')
    expected = {'version': '0.32.3', 'revision': '19601207e9a0de51e03ee6ec0c3c5f3784275075'}
    if mlx['state'] != expected or mlx['location'] != 'https://github.com/ml-explore/mlx-swift':
        raise ValueError('Review the MLX patches and the pinned upstream revision before building')
    subprocess.run(['swift', 'package', '--package-path', VLM, '--scratch-path', CACHE,
                    '--only-use-versions-from-resolved-file', 'resolve'], check=True)
    prepare(CHECKOUT, mlx['state']['revision'], PACKAGE)


def generate(source, output):
    files = sorted(source.glob('*.cpp'))
    if not files:
        raise ValueError(f'No generated MLX sources found in {source}')
    replacements = {}
    text = bytearray()
    for path in files:
        data = path.read_bytes()
        matches = list(LITERAL.finditer(data))
        if len(matches) != 1 or b'\0' in matches[0][1]:
            raise ValueError(f'Unexpected MLX kernel literal in {path}')
        match = matches[0]
        call = f'return ::ohmyshot::kernelText() + {len(text)};'.encode()
        replacements[path] = data[:match.start()] + call + data[match.end():]
        text.extend(match[1])
        text.append(0)

    packed = compress(bytes(text))
    definition = implementation(packed, len(text))
    declaration = b'namespace ohmyshot { const char* kernelText(); }\n'
    output.mkdir(parents=True, exist_ok=True)
    roots = []
    for path, body in replacements.items():
        target = output / path.name
        write_if_changed(target, (definition if path == files[0] else declaration) + body)
        roots.extend(mappings(path, target))
    overlay = json.dumps({'version': 0, 'roots': roots}, indent=2)
    write_if_changed(output / 'overlay.json', overlay.encode())
    print(f'Packed {len(files)} MLX sources from {len(text)} to {len(packed)} bytes.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prepare', action='store_true', help='Prepare the local package for XcodeGen')
    if parser.parse_args().prepare:
        prepare_package()
    else:
        generate(SOURCE, OUTPUT)
