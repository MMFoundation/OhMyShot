"""Synthetic L3 corpus, scoring, and runner checks. No model, renderer or network needed."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, Mock, patch


TOOLS = Path(__file__).resolve().parents[2] / "Tools/l3-spike"
with patch.object(sys, "path", [str(TOOLS), *sys.path]):
    import render
    import screen_score
    import vlm_score


class L3Tests(unittest.TestCase):
    def setUp(self):
        paths = patch.object(sys, "path", [str(TOOLS), *sys.path])
        paths.start()
        self.addCleanup(paths.stop)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve() / "synthetic corpus"
        self.root.mkdir()
        self.result = self.root / "out.json"

    def cli(self, script, *args, modules=None):
        self.out, self.err = io.StringIO(), io.StringIO()
        with patch.object(sys, "path", [str(TOOLS), *sys.path]), patch.dict(sys.modules, modules or {}), \
                patch.object(sys, "argv", [script, *map(str, args)]), redirect_stdout(self.out), redirect_stderr(self.err):
            runpy.run_path(str(TOOLS / script), run_name="__main__")
        return self.out.getvalue()

    def test_formula_generators_create_dirs_and_keep_previous_set_on_failure(self):
        corpus = self.root / "new/formulas"

        def draw(tex, path, *options):
            if fail and path.stem.endswith(("s2", "p2")):
                return False
            path.write_bytes(b"changed" if fail else b"original")
            return True

        with patch.object(render, "load", return_value=[("f01", "x")]), patch.object(render, "render_png", side_effect=draw):
            fail = False
            self.cli("render_font.py", corpus)
            with redirect_stdout(io.StringIO()):
                render.render_corpus(corpus, {"s1": (96,), "s2": (192,)})
            self.assertEqual({p.stem for p in corpus.iterdir()}, {"f01_x2", "f01_p2", "f01_s1", "f01_s2"})
            fail = True
            with self.assertRaisesRegex(SystemExit, "Failed renders: 1"):
                self.cli("render_font.py", corpus)
            self.assertIn("FAILED f01 p2", self.err.getvalue())
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                render.render_corpus(corpus, {"s1": (96,), "s2": (192,)})
            self.assertEqual({p.read_bytes() for p in corpus.iterdir()}, {b"original"})

    def test_tables_and_charts_publish_only_fresh_complete_pairs(self):
        tables, charts = self.root / "new/tables", self.root / "new/charts"
        for lang in ("en", "zh"):
            (self.root / f"table-{lang}.png").write_bytes(b"bench")

        def draw(command, **options):
            self.assertTrue(options["check"])
            if command[0] == "magick":
                self.assertEqual(Path(command[1]).read_bytes(), b"raw")
                Path(command[-1]).write_bytes(b"trimmed")
            else:
                raw = Path(next(a.split("=", 1)[1] for a in command if a.startswith("--screenshot=")))
                self.assertFalse(raw.exists())
                if problem and "_2x" in raw.name:
                    if problem == "exit":
                        raise subprocess.CalledProcessError(9, command)
                    return
                raw.write_bytes(b"raw")

        with patch.object(subprocess, "run", side_effect=draw):
            problem = None
            self.cli("tables.py", tables, self.root)
            self.cli("charts.py", tables, charts)
            self.assertEqual(len(list(tables.glob("*.png"))), 26)
            self.assertEqual(len(list(charts.glob("*.png"))), 12)
            self.assertEqual(json.loads((charts / "c-bars-unlabelled.json").read_text())["axis_range"], 50)
            for script, arg, name, problem, error in [
                ("tables.py", self.root, "t-pricing-zh", "exit", subprocess.CalledProcessError),
                ("charts.py", charts, "t-files-en", "absent", ValueError),
            ]:
                previous = list(tables.glob(f"{name}*"))
                for p in previous:
                    p.write_bytes(b"previous")
                with self.assertRaises(error):
                    self.cli(script, tables, arg)
                self.assertEqual({p.read_bytes() for p in previous}, {b"previous"})

    def test_formula_empty_selection_does_not_load_models_or_write(self):
        self.result.write_text("retained")
        (self.root / "missing.png").mkdir()
        dump = self.root / "dump"
        reference = self.root / "f01.f32"
        reference.write_bytes(b"previous")
        pattern = "missing*.png"
        for script, args in [
            ("formula_coreml.py", ["model", "coreml", self.root, self.result, "cpu", "cpu", "", pattern]),
            ("formula_torch.py", ["model", self.root, self.result, "cpu", pattern]),
            ("formula_picture.py", [self.root, pattern]),
            ("formula_picture.py", [self.root, pattern, "--dump", dump]),
            ("formula_picture.py", [self.root, pattern, "--dump", self.root]),
        ]:
            with self.assertRaisesRegex(SystemExit, "No pictures matching") as failure:
                self.cli(script, *args, modules={"numpy": None, "transformers": None})
            self.assertIn("missing*.png", str(failure.exception))
            self.assertIn(str(self.root), str(failure.exception))
            self.assertEqual(self.result.read_text(), "retained")
            self.assertFalse(dump.exists())
            self.assertEqual(reference.read_bytes(), b"previous")

    def test_coreml_counts_predictions_including_only_real_eos(self):
        for name in ("f01_s1", "f02_s1", "f03_s1", "f04_s1"):
            (self.root / f"{name}.png").touch()
        ct, encoder, decoder, processor = MagicMock(), MagicMock(), MagicMock(), MagicMock()
        ct.models.MLModel.side_effect = [encoder, decoder]
        decoder.get_spec().description.input[2].type.multiArrayType.shape = [3]
        decoder.predict.side_effect = [{"next": SimpleNamespace(reshape=lambda _, n=n: [n])} for n in [2, 7, 7, 2, 7, 7, 7]]
        processor.post_process.return_value = ["formula"]
        np = MagicMock()
        np.median.return_value = np.mean.return_value = 0
        modules = {"numpy": np, "coremltools": ct, "PIL": Mock(), "usage": Mock(), "darkfix": Mock(),
                   "transformers": SimpleNamespace(AutoProcessor=Mock(from_pretrained=Mock(return_value=processor)))}
        args = ["formula_coreml.py", "model", "coreml", self.root, self.result, "cpu", "cpu", "", "f0[1-3]*.png"]
        output = self.cli(*args, modules=modules)
        self.assertEqual(decoder.predict.call_count, 7)
        self.assertEqual(output.count("1 steps"), 1)
        self.assertEqual(output.count("3 steps"), 2)
        self.assertEqual(set(json.loads(self.result.read_text())), {"f01_s1", "f02_s1", "f03_s1"})
        ct.models.MLModel.side_effect = [encoder, decoder]
        decoder.get_spec().description.input[2].type.multiArrayType.shape = [0]
        with self.assertRaisesRegex(SystemExit, "at least one step"):
            self.cli(*args, modules=modules)
        self.assertEqual(decoder.predict.call_count, 7)

    def test_empty_screens_missing_readings_and_empty_truth_are_not_perfect(self):
        self.result.write_text("{}")
        with self.assertRaises(SystemExit):
            self.cli("screen_score.py", self.root, self.result)
        self.assertIn("matched 0/0", self.err.getvalue())
        (self.root / "screen.png").touch()
        (self.root / "screen.txt").write_text("")
        for readings in ({}, {"other": {"text": "text"}}, {"screen": {"text": "text"}}):
            self.result.write_text(json.dumps(readings))
            with self.assertRaises(SystemExit):
                self.cli("screen_score.py", self.root, self.result, self.root / "real-%s.txt")
            self.assertIn("no scorable lines", self.err.getvalue())
            self.assertNotIn("100.0%", self.out.getvalue())

    def test_partial_coverage_and_plain_code_vs_structured_markup(self):
        code = "Array<Int>|cat"
        truth = self.root / "one.txt"
        truth.write_text(code)
        (self.root / "real-one.txt").write_text(code)
        self.result.write_text(json.dumps({"one": {"text": "<p>**text**</p>"}}))

        def exact(lines, text):
            self.assertEqual(lines, [text])
            return [0], [len(text)]

        with patch.object(screen_score, "distances", side_effect=exact), redirect_stdout(io.StringIO()) as output:
            self.assertTrue(screen_score.score_reading(self.root, ["one", "two"], str(self.root / "real-%s.txt")))
            truth.write_text("text")
            self.assertTrue(screen_score.score_reading(self.root, ["one", "two"], str(self.result)))
        self.assertEqual(output.getvalue().count("matched 1/2"), 2)
        self.assertEqual(output.getvalue().count("two: missing reading"), 2)

    def test_markdown_keeps_missing_cells(self):
        rows = [["A", "B", "C"], ["", "B", ""], ["A", "", "C"]]
        self.assertEqual(vlm_score.parse_table("|A|B|C|\n|---|---|---|\n||B||\n|A||C|"), rows)
        self.assertEqual(vlm_score.parse_table("A|B|C\n---|---|---\n|B|\nA||C"), rows)
        self.assertEqual(vlm_score.parse_table("||B|\n|A||"), [["", "B"], ["A", ""]])

    def test_chart_error_uses_axis_and_missing_labels_stay_in_denominator(self):
        for name, data in {
            "bars": {"labelled": False, "axis_range": 50, "rows": [["Mon", "20"], ["Tue", "35"], ["Wed", "0"]]},
            "labels": {"labelled": True, "rows": [["Jan", "10"], ["Feb", "20"]]},
        }.items():
            (self.root / f"{name}.json").write_text(json.dumps(data))
        self.result.write_text(json.dumps({"bars_1x": {"text": "Mon|25\nTue|30\nWed|5"}, "labels_1x": {"text": "Jan|10"}}))
        output = self.cli("vlm_score.py", "chart", self.root, self.result)
        self.assertIn("categories 4/5; written values 1/2", output)
        self.assertIn("10.0% of the axis range", output)
        legacy = {"labelled": False, "rows": [["Mon", "20"]]}
        (self.root / "c-bars-unlabelled.json").write_text(json.dumps(legacy))
        self.result.write_text(json.dumps({"c-bars-unlabelled_1x": {"text": "Mon|25"}}))
        self.assertIn("10.0% of the axis range", self.cli("vlm_score.py", "chart", self.root, self.result))
        (self.root / "c-bars-unlabelled.json").write_text(json.dumps({**legacy, "axis_range": 0}))
        with self.assertRaisesRegex(SystemExit, "axis_range"):
            self.cli("vlm_score.py", "chart", self.root, self.result)

    def test_mlx_duplicate_stems_are_rejected_before_loading(self):
        for args in (["vlm_mlx.py", "model", "OCR:"], ["uocr_mlx.py", "model"]):
            with self.assertRaisesRegex(SystemExit, "a/case.png and b/case.png"):
                self.cli(*args, self.result, "a/case.png", "b/case.png", modules={"mlx": None})
        self.assertFalse(self.result.exists())

    def test_mlx_peak_in_both_orders_and_one_pixel_bands(self):
        with patch.dict(sys.modules), patch("ctypes.CDLL"):
            sys.modules.pop("usage", None)
            import usage
            usage.usage = Mock(return_value={"peak_footprint_mb": 1, "cpu_s": 1, "cpu_energy_j": 1})
        for args, peaks in [(["vlm_mlx.py", "model", "OCR:", self.result], [5, 1]),
                            (["uocr_mlx.py", "model", self.result, "--bands", "1"], [1, 5])]:
            mx, vlm, pil, np = Mock(), Mock(), Mock(), MagicMock()
            mx.get_peak_memory.side_effect = [n * 10**9 for n in peaks]
            vlm.load.return_value = Mock(), Mock()
            vlm.generate.return_value = SimpleNamespace(text="text", generation_tokens=12, generation_tps=6, prompt_tokens=8, prompt_tps=4)
            picture = pil.Image.open.return_value.convert.return_value
            picture.height, picture.width = 2, 1
            np.argmin.side_effect = [0, 0]
            output = self.cli(*args, "one.png", "two.png", modules={
                "mlx": SimpleNamespace(core=mx), "mlx.core": mx, "mlx_vlm": vlm, "mlx_vlm.prompt_utils": Mock(),
                "usage": usage, "PIL": pil, "numpy": np,
            })
            result = json.loads(self.result.read_text())
            self.assertEqual([v["peak_gb"] for v in result.values()], peaks)
            self.assertIn("decode 6 tok/s; mlx peak 5.00 GB", output)
            self.assertIn("[model ", output)
            if args[0] == "uocr_mlx.py":
                self.assertEqual(result["one"]["pages"], 2)
                self.assertEqual([c.args[0] for c in picture.crop.call_args_list[:2]], [(0, 0, 1, 1), (0, 1, 1, 2)])

    def test_drivers_reject_failed_runs_and_scorers_without_reusing_old_outputs(self):
        for file in ("vlm_all.sh", "uocr_all.sh", "mlx_runs.py", "model_sources.py"):
            shutil.copyfile(TOOLS / file, self.root / file)
        for name in ("venv", "venv-uocr"):
            binary = self.root / name / "bin/python"
            binary.parent.mkdir(parents=True)
            binary.symlink_to(sys.executable)
        for name in ("bench/case one", "bench/table-en", "bench/tall-page", "tables/t_1x", "screens/s", "f01_d2"):
            image = self.root / "corpus" / f"{name}.png"
            image.parent.mkdir(parents=True, exist_ok=True)
            image.touch()
        energy = self.root / "energy"
        energy.write_text('#!/bin/sh\nshift\n"$@"\ncode=$?\necho "[energy] fixture" >&2\nexit "$code"\n')
        energy.chmod(0o700)
        for name in ("vlm_score.py", "screen_score.py"):
            (self.root / name).write_text("""
import json, os, sys
from pathlib import Path
assert json.loads(Path(sys.argv[-1]).read_text())
Path("scored").touch()
print("fixture score")
if os.environ["FAIL"] == "score":
    sys.exit("score failed")
""")
        for kind, name in (("vlm", "paddle-8"), ("vlm", "glm-8"), ("uocr", "uocr2-8")):
            (self.root / f"{kind}_mlx.py").write_text("""
import json, os, sys
from pathlib import Path
vlm = Path(__file__).name == "vlm_mlx.py"
assert Path(sys.argv[1]).parent.name == ("mlx" if vlm else "models")
out, *images = sys.argv[3 if vlm else 2:]
task = Path(out).stem
if vlm:
    text = "Text Recognition:" if Path(sys.argv[1]).name.startswith("glm") else "OCR:"
    assert sys.argv[2] == {"text": text, "table": "Table Recognition:", "formula": "Formula Recognition:"}[task]
if task == "tall":
    assert images[:2] == ["--bands", "1128"]
    images = images[2:]
if task == "text":
    assert [Path(p).stem for p in images] == ["case one", "tall-page"]
print("[fixture] summary")
if os.environ["FAIL"] == "model":
    sys.exit("model failed")
if os.environ["FAIL"] != "missing":
    Path(out).write_text(json.dumps({Path(p).stem: {"text": os.environ["FAIL"] or "fresh"} for p in images}))
""")
            target = self.root / "out" / kind / name
            scored = self.root / "scored"
            for failure in ("", "model", "missing", "score"):
                scored.unlink(missing_ok=True)
                result = subprocess.run(["/bin/zsh", self.root / f"{kind}_all.sh", name], cwd=self.root, timeout=15,
                                        env={**os.environ, "L3": str(self.root), "FAIL": failure}, text=True, capture_output=True)
                if not failure:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    previous = {p.name: p.read_bytes() for p in target.iterdir()}
                    self.assertEqual(result.stdout, (target / "report.txt").read_text())
                    self.assertEqual(result.stdout.count("fixture score"), 3 if kind == "vlm" else 5)
                    continue
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Incomplete text" if failure == "missing" else f"{failure} failed", result.stderr)
                self.assertNotIn("fixture score", result.stdout)
                self.assertEqual(scored.exists(), failure == "score")
                self.assertEqual({p.name: p.read_bytes() for p in target.iterdir()}, previous)


if __name__ == "__main__":
    unittest.main()
