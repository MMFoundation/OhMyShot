import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("build_diagnostics", ROOT / "Scripts/build_diagnostics.py")
diagnostics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(diagnostics)


class BuildDiagnosticsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.log = self.root / "build.log"

    def test_only_repo_source_error_lines_are_normalized(self):
        source = self.root / "Packages/OhMyShotKit/Sources/OMSCapture/Overlay/OverlayController.swift"
        generated = self.root / "build/Generated.swift"
        external = Path(self.temp.name).parent / "outside.swift"
        self.log.write_text(
            "\n".join([
                f"{source}:41:8: error: cannot find 'snapshot' in scope",
                f"{source}:41:8: error: cannot find 'snapshot' in scope",
                f"{source}:42:8: warning: unused value",
                f"{generated}:1:1: error: generated code failed",
                f"{external}:2:3: error: outside the repository",
                "error: module emission failed without a source location",
            ]),
            encoding="utf-8",
        )

        self.assertEqual(
            diagnostics.source_diagnostics(self.log, self.root),
            ["Packages/OhMyShotKit/Sources/OMSCapture/Overlay/OverlayController.swift:41:8: error: cannot find 'snapshot' in scope"],
        )

    def test_relative_source_paths_are_accepted(self):
        self.log.write_text(
            "Packages/OhMyShotKit/Sources/OMSCapture/ScreenCapturer.swift:12:4: error: invalid capture target\n",
            encoding="utf-8",
        )

        self.assertEqual(
            diagnostics.source_diagnostics(self.log, self.root),
            ["Packages/OhMyShotKit/Sources/OMSCapture/ScreenCapturer.swift:12:4: error: invalid capture target"],
        )

    def test_missing_log_has_no_diagnostics(self):
        self.assertEqual(diagnostics.source_diagnostics(self.root / "missing.log", self.root), [])
