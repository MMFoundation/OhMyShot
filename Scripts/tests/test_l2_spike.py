"""Exercise L2 case selection and scores without loading any models."""
from contextlib import redirect_stdout
from importlib.util import find_spec
import io
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, Mock, patch


TOOLS = Path(__file__).resolve().parents[2] / "Tools"
L2 = TOOLS / "l2-spike"
with patch.object(sys, "path", [str(L2), str(TOOLS / "l3-spike"), *sys.path]), \
        patch.dict(sys.modules, {name: Mock() for name in ("cv2", "numpy", "pyclipper", "yaml")}):
    import ppocr
    import vlm_score


class L2Tests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.result = self.root / "out.json"
        self.bench = self.root / "l1.json"
        (self.root / "det_sizes.txt").write_text("736x1280 1600x2560")
        (self.root / "rec_widths.txt").write_text("320 480")
        self.images = {}
        self.ct = MagicMock()
        self.calls = []

    def case(self, name, size=(736, 1280)):
        path = self.root / f"{name}.png"
        path.touch()
        self.images[str(path)] = SimpleNamespace(shape=size)
        (self.root / f"{name}.truth.txt").write_text("ok")

    def cli(self, script, *args):
        def pipeline(det, rec, decoder, rec_batch=6):
            def read(image, timings=None):
                self.calls.append((image.shape, timings is None))
                if script == "run_coreml.py":
                    det(SimpleNamespace(shape=(1, 3, *image.shape)))
                if timings is not None:
                    timings.update(total=1, det=1, rec=0, post=0, lines=0)
                return []
            return read

        modules = {"coremltools": self.ct, "onnxruntime": Mock(), "numpy": MagicMock(), "ppocr": ppocr,
                   "cv2": SimpleNamespace(imread=self.images.__getitem__)}
        argv = [script, str(L2), str(self.root), *map(str, args)]
        self.out = io.StringIO()
        with patch.dict(sys.modules, modules), patch.object(sys, "path", sys.path.copy()), patch.object(sys, "argv", argv), \
                patch.object(ppocr, "Pipeline", pipeline), patch.object(ppocr, "Decoder"), redirect_stdout(self.out):
            return runpy.run_path(str(L2 / script), run_name="__main__")

    def coreml(self, *prefixes):
        return self.cli("run_coreml.py", self.root, self.root, self.result, "enum", "cpu", *prefixes)

    def test_conversion_refreshes_existing_detectors_and_recognizers(self):
        class Module:
            def __call__(self, x):
                return self.forward(x)

        packages = [self.root / f"{kind}_small_{variant}.mlpackage"
                    for kind in ("det", "rec") for variant in ("enum", "range")]
        for package in packages:
            package.mkdir()
            (package / "weights").write_text("old")
        modules = {name: MagicMock() for name in ("torch", "transformers", "numpy", "onnxruntime", "coremltools", "ctfix")}
        modules["torch"].nn.Module = Module
        modules["numpy"].abs.return_value.max.return_value = 0.0
        modules["coremltools"].convert.return_value.save.side_effect = (
            lambda path: (Path(path) / "weights").write_text("new"))
        script = str(L2 / "convert_coreml.py")
        with patch.dict(sys.modules, modules), patch.object(sys, "path", sys.path.copy()), redirect_stdout(io.StringIO()), \
                patch.object(sys, "argv", [script, str(self.root / "models"), str(self.root)]):
            runpy.run_path(script, run_name="__main__")
        for package in packages:
            self.assertEqual((package / "weights").read_text(), "new", package.name)

    @unittest.skipUnless(sys.platform == "darwin", "Probe requires the macOS Swift SDK")
    def test_probe_reuses_only_matching_package_contents(self):
        # Run the probe's cache lookup with a copy-only compiler, stopping before Core ML loads anything.
        prefix, marker, _ = (L2 / "probe.swift").read_text().partition("let configuration = MLModelConfiguration()")
        self.assertTrue(marker)
        source, probe = self.root / "probe.swift", self.root / "probe"
        source.write_text(prefix.replace("import CoreML", "enum MLComputeUnits { case cpuOnly, cpuAndNeuralEngine }") + """
enum MLModel {
    static func compileModel(at package: URL) throws -> URL {
        let copy = package.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: package, to: copy)
        return copy
    }
}
print(try String(contentsOf: compiled.appending(path: "Data/weights"), encoding: .utf8))
""")
        subprocess.run(["xcrun", "swiftc", source, "-o", probe], check=True)
        cache = self.root / "compiled"

        def run(folder):
            args = [probe, self.root / folder / "model.mlpackage", cache, "cpu", "1"]
            return subprocess.run(args, capture_output=True, text=True)

        for folder, weights in (("first", "A"), ("second", "B"), ("second", "C")):
            data = self.root / folder / "model.mlpackage/Data"
            data.mkdir(parents=True, exist_ok=True)
            (data / "weights").write_text(weights)
            cold = run(folder)
            self.assertEqual(cold.returncode, 0, cold.stderr)
            self.assertEqual(cold.stdout.splitlines()[-1], weights)
            self.assertEqual(run(folder).stdout, weights + "\n")
        self.assertEqual(run("first").stdout, "A\n")
        (self.root / "second/model.mlpackage/Data/weights").write_text("A")
        self.assertEqual(run("second").stdout, "A\n")
        self.assertEqual(run("missing").returncode, 1)

    def test_empty_or_unsupported_selection(self):
        self.case("tall-page", (4000, 768))
        with self.assertRaisesRegex(SystemExit, "No matching PNG"):
            self.coreml("missing")
        self.ct.models.MLModel.assert_not_called()
        with self.assertRaisesRegex(SystemExit, "No supported cases"):
            self.coreml("tall")
        report = json.loads(self.result.read_text())
        self.assertIsNone(report["first_call_s"])
        self.assertEqual(report["skipped"][0]["id"], "tall-page")
        self.assertIn("4000x768", report["skipped"][0]["reason"])

    def test_warm_first_supported_and_propagate_unrelated_failures(self):
        self.case("tall-page", (4000, 768))
        self.case("ui")
        self.case("window")
        runner = self.coreml()
        self.assertEqual(self.calls, [((4000, 768), True), ((736, 1280), True),
                                      ((736, 1280), False), ((736, 1280), False)])
        report = json.loads(self.result.read_text())
        self.assertEqual([c["id"] for c in report["cases"]], ["ui", "window"])
        with self.assertRaises(runner["UnsupportedShape"]):
            runner["run_rec"](SimpleNamespace(shape=(1, 3, 48, 481)))
        self.ct.models.MLModel.return_value.predict.side_effect = [{"prob": MagicMock()}, ValueError("broken model")]
        with self.assertRaisesRegex(ValueError, "broken model"):
            self.coreml("ui")

    def test_failed_and_missing_l1_are_unavailable_but_zero_is_measured(self):
        for name in ("failed", "unscored", "missing", "ok"):
            self.case(name)
        (self.root / "failed.l1.txt").write_text("error: not OCR")
        cases = [{"id": "failed", "error": "not OCR", "score": {"cerContent": 0}},
                 {"id": "unscored", "score": None}, {"id": "ok", "score": {"cerContent": 0}, "output": "OK"}]
        self.bench.write_text(json.dumps([{"engine": "l1", "cases": cases}]))
        self.cli("run_ort.py", self.root, self.bench, self.result, "cpu", "small")
        results = {r["id"]: (r["cer_l1_python"], r["cer_l1_bench"]) for r in json.loads(self.result.read_text())["cases"]}
        self.assertEqual(results, {"failed": (None, None), "missing": (None, None), "unscored": (None, None), "ok": (1, 0)})
        self.assertEqual(self.out.getvalue().count("L1 unavailable (bench unavailable)"), 3)
        self.assertRegex(self.out.getvalue(), r"L1\s+100\.0% \(bench\s+0\.0%\)")

    @unittest.skipUnless(find_spec("regex"), "Unicode fixtures require the spikes' regex dependency")
    def test_both_spikes_match_swift_content_scores(self):
        for output, truth, expected in [
            ("", "𠀀", 1), ("A", "A👩‍💻", 0), ("", "©︎", 1), ("", "©️", 0),
            ("A,...", "Ａ，…", 0), ("é", "e\u0301", 0), ("X", "A\u20ddX", 0.5),
            ("two", " ", 1), ("", "", 0), ("12", "1", 1),
        ]:
            with self.subTest(output=output, truth=truth):
                self.assertEqual(ppocr.content_cer(output, truth), expected)
                self.assertEqual(vlm_score.cer(vlm_score.content(output), vlm_score.content(truth)), expected)


if __name__ == "__main__":
    unittest.main()
