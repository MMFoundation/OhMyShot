import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    'compact', Path(__file__).resolve().parents[1] / 'compact-frameworks.py')
compact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compact)


class CompactFrameworksTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / 'OhMyShot.app'
        self.frameworks = self.app / 'Contents/Frameworks'

    def framework(self, name):
        framework = self.frameworks / (name + '.framework')
        version = framework / 'Versions/A'
        module = version / 'Modules' / (name + '.swiftmodule')
        module.mkdir(parents=True)
        (module / 'arm64-apple-macos.swiftmodule').write_bytes(b'module')
        (version / name).write_bytes(b'runtime')
        (version / 'Resources').mkdir()
        (version / 'Resources/Info.plist').write_bytes(b'plist')
        (framework / 'Versions/Current').symlink_to('A')
        for item in [name, 'Resources', 'Modules']:
            (framework / item).symlink_to('Versions/Current/' + item)
        return framework

    def test_installed_size_counts_helpers_and_skips_framework_links(self):
        self.framework('OMSRuntime')
        helper = self.app / 'Contents/MacOS/reader'
        helper.parent.mkdir()
        helper.write_bytes(b'helper')
        self.assertEqual(compact.installed_size(self.app), len(b'helpermoduleruntimeplist'))
        compact.trim(self.app)
        self.assertEqual(compact.installed_size(self.app), len(b'helperruntimeplist'))

    def test_only_embedded_swift_modules_are_removed_once(self):
        first = self.framework('OMSCore')
        third_party = self.framework('Sparkle')
        self.assertEqual(compact.trim(self.app), [first])
        self.assertFalse((first / 'Modules').is_symlink())
        self.assertFalse((first / 'Versions/A/Modules').exists())
        self.assertTrue((third_party / 'Modules').is_dir())
        self.assertEqual((first / 'OMSCore').read_bytes(), b'runtime')
        self.assertEqual((first / 'Resources/Info.plist').read_bytes(), b'plist')
        self.assertEqual(compact.trim(self.app), [])

    def test_unknown_content_stops_before_modifying_any_framework(self):
        first = self.framework('OMSCore')
        other = self.framework('OMSOCR')
        (other / 'Modules/picture.png').write_bytes(b'payload')
        with self.assertRaises(ValueError):
            compact.trim(self.app)
        self.assertTrue((first / 'Modules').is_dir())
        self.assertTrue((other / 'Modules/picture.png').exists())

    def test_never_follows_a_reference_outside_the_bundle(self):
        framework = self.framework('OMSOCR')
        version = framework / 'Versions/A'
        external = self.root / 'external'
        version.rename(external)
        version.symlink_to(external)
        with self.assertRaises(ValueError):
            compact.trim(self.app)
        self.assertTrue((external / 'Modules').is_dir())

    def test_failed_signature_verification_keeps_the_original(self):
        framework = self.framework('OMSCore')

        def run(command, **kwargs):
            if command[0] == 'ditto':
                shutil.copytree(command[1], command[2], symlinks=True)
            elif '--verify' in command:
                raise subprocess.CalledProcessError(1, command)

        with patch.object(compact, 'local_identity', return_value='-'), patch.object(compact.subprocess, 'run', run):
            with self.assertRaises(subprocess.CalledProcessError):
                compact.compact_build(self.app)
        self.assertTrue((framework / 'Modules').is_dir())
        self.assertEqual(list(self.root.iterdir()), [self.app])
