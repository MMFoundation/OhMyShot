import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("l10n", Path(__file__).resolve().parents[1] / "l10n.py")
l10n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(l10n)


def unit(value, state="translated"):
    return {"stringUnit": {"value": value, "state": state}}


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        root = patch.object(l10n, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)
        self.path = self.root / "App/Localizable.xcstrings"
        self.path.parent.mkdir()
        self.export = self.root / "de.json"
        self.count = {"one": unit("%lld picture"), "other": unit("%lld pictures")}
        self.strings = {
            "count": {"localizations": {"en": {"variations": {"plural": self.count}}}},
            "title": {"localizations": {"en": unit("Title %@", "new")}},
            "File {app} {date}": {},
        }
        l10n.save(self.path, {"strings": self.strings})

    def run_cli(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = l10n.main(args)
        return status, output.getvalue()

    def test_absent_empty_and_new_sources_are_distinct(self):
        self.assertEqual(l10n.english("Key", {}), "Key")
        self.assertEqual(l10n.english("Key", {"localizations": {"en": unit("")}}), "")
        self.assertEqual(l10n.english("title", self.strings["title"]), "Title %@")
        self.assertIsNone(l10n.translation(self.strings["title"], "en"))
        self.assertEqual(l10n.english("count", self.strings["count"])["one"], "%lld picture")

    def test_templates_and_shortcuts_preserve_counts_in_any_order(self):
        source = "{app} {date} {date} {json:path.to.link} ${applicationName}"
        self.assertFalse(l10n.problems(source, "${applicationName} {date} {app} {json:path.to.link} {date}"))
        for token in ("{app}", "{date}", "{json:path.to.link}", "${applicationName}"):
            self.assertTrue(l10n.problems(source, source.replace(token, "", 1)))
            self.assertTrue(l10n.problems(source, source + token))
        self.assertTrue(l10n.problems(source, source.replace("path.to.link", "link")))
        self.assertFalse(l10n.problems("Literal { without a matching } and {{app}}", "Literal braces"))
        self.assertFalse(l10n.problems("%@ %lld", "%2$lld %1$@"))

    def test_plural_checks_require_other_and_known_categories(self):
        source = l10n.english("count", self.strings["count"])
        for forms in ({}, {"one": "%lld Bild"}, {"": "%lld", "other": "%lld"}, {"other": "%@ Bilder"}):
            self.assertTrue(l10n.problems(source, forms))
        self.assertFalse(l10n.problems(source, {"other": "%lld Bilder"}))
        self.strings["count"]["localizations"]["de"] = {"variations": {"plural": {"one": unit("%lld Bild")}}}
        l10n.save(self.path, {"strings": self.strings})
        self.assertEqual(self.run_cli("check")[0], 1)

    def test_import_uses_current_catalog_and_preserves_valid_siblings(self):
        self.assertEqual(self.run_cli("export", "de", self.export, "--all")[0], 0)
        data = l10n.load(self.export)
        for entry in data["strings"]:
            entry["translation"] = {"count": "%lld Bilder", "title": "Titel %@", "File {app} {date}": "{date} {app}"}[entry["key"]]
        self.export.write_text(json.dumps(data))
        del self.strings["File {app} {date}"]
        self.strings["title"]["localizations"]["en"] = unit("Title %lld")
        l10n.save(self.path, {"strings": self.strings})
        status, log = self.run_cli("import", self.export)
        self.assertEqual(status, 1)
        self.assertIn("English changed", log)
        self.assertIn("no longer translatable", log)
        updated = l10n.load(self.path)["strings"]
        self.assertNotIn("de", updated["title"]["localizations"])
        self.assertNotIn("File {app} {date}", updated)
        self.assertEqual(l10n.translation(updated["count"], "de"), {"other": "%lld Bilder"})
        self.assertEqual(self.run_cli("check")[0], 0)

    def test_invalid_export_and_rejected_plural_leave_files_unchanged(self):
        self.assertEqual(self.run_cli("export", "--all")[0], 2)
        self.assertEqual(self.run_cli("export", "de", "a", "b")[0], 2)
        with patch.object(l10n, "export") as export:
            self.assertEqual(self.run_cli("export", "de", "--all")[0], 0)
            export.assert_called_once_with("de", None, True)
        self.run_cli("export", "de", self.export)
        data = l10n.load(self.export)
        before = self.path.read_bytes()
        next(entry for entry in data["strings"] if entry["key"] == "count")["translation"] = {"one": "%lld Bild"}
        self.export.write_text(json.dumps(data))
        self.assertEqual(self.run_cli("import", self.export)[0], 1)
        self.assertEqual(self.path.read_bytes(), before)
