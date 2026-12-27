"""Keep metadata extraction scoped to the products that declare actions."""
from collections import Counter
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'build/Build/Products/Release/OhMyShot.app'
DESKTOP_ICONS_PHRASE = '${operation} desktop icons with ${applicationName}'


class AppIntentTests(unittest.TestCase):
    def test_desktop_icon_phrases_keep_the_operation_in_every_language(self):
        catalog = json.loads((ROOT / 'App/AppShortcuts.xcstrings').read_bytes())['strings']
        labels = json.loads((ROOT / 'App/Localizable.xcstrings').read_bytes())['strings']
        languages = {language for entry in catalog.values() for language in entry['localizations']}
        phrases = catalog[DESKTOP_ICONS_PHRASE]['localizations']
        self.assertEqual(set(phrases), languages)
        for language, phrase in phrases.items():
            value = phrase['stringUnit']['value']
            self.assertEqual(value.count('${operation}'), 1, language)
            self.assertEqual(value.count('${applicationName}'), 1, language)
            verbs = [key if language == 'en' else labels[key]['localizations'][language]['stringUnit']['value']
                     for key in ('Hide', 'Show', 'Toggle')]
            hide, show, toggle = (value.replace('${operation}', verb) for verb in verbs)
            self.assertEqual(len({hide, show, toggle}), 3, language)
            if language == 'fr':
                self.assertEqual(toggle, 'Afficher ou masquer les icônes du bureau avec ${applicationName}')
            if language == 'ja':
                self.assertEqual(hide, '${applicationName}でデスクトップアイコンを隠す')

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
        desktop = next(item for item in extracted['autoShortcuts']
                       if item['actionIdentifier'] == 'DesktopIconsIntent')
        self.assertEqual([phrase['key'] for phrase in desktop['phraseTemplates']], [DESKTOP_ICONS_PHRASE])
        operation = next(item for item in extracted['actions']['DesktopIconsIntent']['parameters']
                         if item['name'] == 'operation')
        enum_id = operation['valueType']['linkEnumeration']['wrapper']['identifier']
        options = next(item for item in extracted['enums'] if item['identifier'] == enum_id)
        self.assertEqual({item['identifier'] for item in options['cases']}, {'hide', 'show', 'toggle'})
