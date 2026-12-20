"""Keep metadata extraction scoped to the products that declare actions."""
from collections import Counter
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'build/Build/Products/Release/OhMyShot.app'


class AppIntentTests(unittest.TestCase):
    def test_shared_leaf_libraries_and_the_share_extension_do_not_declare_app_intents(self):
        for target in ('Extensions/Share', 'Packages/OhMyShotSupport/Sources/OMSPixels',
                       'Packages/OhMyShotSupport/Sources/OMSProcessSupport'):
            files = list((ROOT / target).rglob('*.swift'))
            self.assertTrue(files, target)
            for path in files:
                self.assertNotRegex(path.read_text(), r'\bimport\s+AppIntents\b', str(path))

    @unittest.skipUnless(APP.is_dir(), 'Run after Scripts/release.sh --build-only')
    def test_release_contains_every_shortcuts_action_and_automatic_shortcut(self):
        source = (ROOT / 'App/Intents/OhMyShotIntents.swift').read_text()
        actions = set(re.findall(r'\bstruct\s+(\w+)\s*:\s*AppIntent\b', source))
        shortcuts = re.findall(r'\bAppShortcut\(\s*intent:\s*(\w+)\(', source)
        self.assertTrue(actions)
        self.assertTrue(shortcuts)
        metadata = APP / 'Contents/Resources/Metadata.appintents/extract.actionsdata'
        extracted = json.loads(metadata.read_bytes())
        self.assertEqual(set(extracted['actions']), actions)
        self.assertEqual(Counter(item['actionIdentifier'] for item in extracted['autoShortcuts']),
                         Counter(shortcuts))
