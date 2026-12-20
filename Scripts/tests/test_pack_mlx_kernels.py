import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    'pack_mlx', Path(__file__).resolve().parents[1] / 'pack-mlx-kernels.py')
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class KernelPackTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='kernel sources ')
        self.addCleanup(directory.cleanup)
        root = Path(directory.name).resolve()
        self.source = root / 'checkout'
        self.output = root / 'generated'
        self.source.mkdir()

    def test_rejects_a_missing_checkout_or_changed_literal_format(self):
        with self.assertRaisesRegex(ValueError, 'No generated MLX sources'):
            pack.generate(self.source, self.output)
        source = self.source / 'changed.cpp'
        for body in [b'return "different";', b'return R"preamble(a)preamble";' * 2,
                     b'return R"preamble(abc\0def)preamble";']:
            source.write_bytes(body)
            with self.assertRaisesRegex(ValueError, 'Unexpected MLX kernel literal'):
                pack.generate(self.source, self.output)
        self.assertFalse(self.output.exists())

    def test_compression_round_trip_must_match(self):
        with patch.object(pack.subprocess, 'check_output', side_effect=[b'packed', b'different']):
            with self.assertRaisesRegex(ValueError, 'round trip failed'):
                pack.compress(b'original')

    def test_unmanaged_package_is_never_replaced(self):
        self.output.mkdir()
        (self.output / 'Package.swift').write_text('Local package')
        with self.assertRaisesRegex(ValueError, 'unmanaged package'):
            pack.prepare(self.source, 'unrelated', self.output)
        self.assertEqual((self.output / 'Package.swift').read_text(), 'Local package')

    def test_unexpected_metal_headers_are_rejected(self):
        header = self.source / 'changed.h'
        header.write_text('new upstream implementation\n')
        changes = self.source.parent / 'change.patch'
        changes.write_text('--- a/changed.h\n+++ b/changed.h\n@@ -1 +1 @@\n-old\n+replacement\n')
        with self.assertRaisesRegex(ValueError, 'MLX compatibility'):
            pack.apply_patch(self.source, changes)
        self.assertEqual(header.read_text(), 'new upstream implementation\n')

    @unittest.skipUnless(pack.CHECKOUT.is_dir(), 'Requires the pinned MLX checkout')
    def test_package_refresh_is_incremental_and_repairs_a_modified_copy(self):
        revision = pack.pin(pack.VLM / 'Package.resolved')['state']['revision']
        source = pack.CHECKOUT / pack.GENERATED / 'metal/complex.h'
        original = source.read_bytes()
        pack.prepare(pack.CHECKOUT, revision, self.output)
        generated = self.output / pack.GENERATED / 'metal/complex.h'
        expected = generated.read_bytes()
        self.assertNotEqual(original, expected)
        before = {p: p.stat().st_mtime_ns for p in self.output.rglob('*') if p.is_file()}
        pack.prepare(pack.CHECKOUT, revision, self.output)
        self.assertEqual(before, {p: p.stat().st_mtime_ns for p in self.output.rglob('*') if p.is_file()})
        generated.write_bytes(b'x' * len(expected))
        stale = self.output / 'Source/MLX/stale.swift'
        stale.touch()
        pack.prepare(pack.CHECKOUT, revision, self.output)
        self.assertFalse(stale.exists())
        self.assertEqual(generated.read_bytes(), expected)
        self.assertEqual(source.read_bytes(), original)

    @unittest.skipUnless(sys.platform == 'darwin' and pack.SOURCE.is_dir(), 'Requires the MLX checkout from an app build')
    def test_every_metal_kernel_compiles_without_extensions_and_has_identical_air(self):
        source = pack.CHECKOUT / pack.GENERATED / 'metal'
        self.output.mkdir()
        kernels = sorted(source.rglob('*.metal'))
        self.assertTrue(kernels)
        compiler = ['xcrun', '--sdk', 'macosx', 'metal', '-c', '-target', 'air64-apple-macos14.0',
                    '-fmetal-math-mode=fast', '-fmetal-math-fp32-functions=fast']
        # AIR includes the absolute input path twice. Give the original and
        # generated trees the same path so the comparison includes all bytes.
        path = self.output / 'metal'
        for folder, name, options in [(source, 'original', []), (pack.SOURCE / 'metal', 'updated', ['-Werror=c++17-extensions'])]:
            shutil.copytree(folder, path)
            for kernel in kernels:
                relative = kernel.relative_to(source)
                with self.subTest(kernel=relative, variant=name):
                    output = self.output / name / relative.with_suffix('.air')
                    output.parent.mkdir(exist_ok=True, parents=True)
                    result = subprocess.run([*compiler, *options, path / relative, '-o', output],
                                            stderr=subprocess.PIPE, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    if name == 'updated':
                        self.assertNotIn('warning:', result.stderr)
                        baseline = self.output / 'original' / relative.with_suffix('.air')
                        self.assertEqual(baseline.read_bytes(), output.read_bytes(), kernel.name)
            shutil.rmtree(path)

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires the same Apple Compression library as the app')
    def test_clang_overlay_preserves_each_kernel_and_never_edits_the_checkout(self):
        first = self.source / 'a.cpp'
        second = self.source / 'b.cpp'
        # The CPU preamble has a global function. The Metal accessors live in a namespace.
        raw = 'line 1\n  // 中文 “label”\n'.encode()
        first.write_bytes(b'const char* first() { return R"preamble(' + raw + b')preamble"; }')
        second.write_bytes(b'namespace gpu { const char* second() { return R"preamble(next)preamble"; } }')
        original = {p: p.read_bytes() for p in self.source.iterdir()}
        pack.generate(self.source, self.output)
        overlay = self.output / 'overlay.json'
        entries = json.loads(overlay.read_bytes())['roots']
        self.assertEqual({Path(item['name']).resolve() for item in entries}, {first, second})
        before = {p: p.stat().st_mtime_ns for p in self.output.iterdir()}
        pack.generate(self.source, self.output)
        self.assertEqual(before, {p: p.stat().st_mtime_ns for p in self.output.iterdir()})
        self.assertEqual(original, {p: p.read_bytes() for p in self.source.iterdir()})
        main = self.output / 'main.cpp'
        main.write_text('''#include <cstdio>
const char* first();
namespace gpu { const char* second(); }
int main() {
    std::fputs(gpu::second(), stdout);
    std::fputs(first(), stdout);
    std::fputs(gpu::second(), stdout);
}
''')
        tool = self.output / 'probe'
        subprocess.run(['xcrun', 'clang++', '-std=c++20', '-ivfsoverlay', overlay,
                        first, second, main, '-lcompression', '-o', tool], check=True)
        self.assertEqual(subprocess.check_output([tool]), b'next' + raw + b'next')
