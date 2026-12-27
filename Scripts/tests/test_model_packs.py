"""Synthetic pack, score and lab checks. No model libraries, renderers, network or app required."""
import contextlib
import hashlib
import http.server
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
PACKS = ROOT / "Tools/model-packs"
with patch.object(sys, "path", [str(PACKS), *sys.path]):
    import pack_support as support
    import layout_pages
    import render
    import score
    import vlm_pack as vlm
    with patch.dict(sys.modules, {"numpy": Mock()}):
        import formula_pack as formula
        import ppocr_pack as ocr


def reports(names):
    return ({"limit": 736, "shapes": ocr.config()["detection"]["shapes"], "widths": ocr.REC_WIDTHS,
             "cases": [{"case": name, "cer": 0.02} for name in names]},
            {"variant": "range", "cases": [{"id": name, "cer_l2": 0.03} for name in reversed(names)]})


def formula_case(name):
    return {"case": name, "variant": name.split("_")[1], "same": True, "ter": 0, "renderFailed": False}


class PackTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.out, self.pack = self.root / "out", self.root / "pack"
        self.out.mkdir()
        self.pack.mkdir()
        self.license = self.root / "license"
        self.license.write_text("License fixture")
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        self.stack.enter_context(contextlib.redirect_stdout(io.StringIO()))

    def report(self, name, body):
        path = self.root / name
        path.write_text(json.dumps(body))
        return path

    def builder(self, module):
        self.stack.enter_context(patch.object(module, "versions", return_value=dict.fromkeys(
            ["mlx", "mlx_vlm", "coremltools", "torch", "transformers"], "test")))
        if module is vlm:
            files = ["config.json", "model.safetensors", "vocabulary.json", "prompts.json", "layout.mlpackage"]
        elif module is formula:
            files = formula.FORMULA_FILES + formula.LAYOUT_FILES
        else:
            files = ocr.ARTIFACTS
        for name in files:
            path = self.out / name
            if name.endswith(".mlpackage"):
                path /= "Data/com.apple.CoreML/weights/weight.bin"
                path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        if module is vlm:
            totals = dict.fromkeys(["pictures", "cer", "cells", "of", "shape", "values"], 1)
            checks = self.report("vlm", dict.fromkeys(["text", "charts", "tables"], totals))
            return lambda pack, layout=None: vlm.assemble(self.out, pack, layout or self.out / "layout.mlpackage", self.license, checks)
        if module is formula:
            for name, repo, files in (("formula", formula.FORMULA, formula.FORMULA_FILES), ("layout", formula.LAYOUT, formula.LAYOUT_FILES)):
                support.record_conversion(self.out, name, {repo: formula.UPSTREAM[repo]}, files)
            checks = self.report("formula", {"cases": [formula_case("f01_" + variant) for variant in formula.VARIANTS]})
            layout = self.report("layout", {"cases": [{"transformers": [], "coreml": []}]})
            return lambda pack: formula.assemble(self.out, pack, self.license, checks, layout)
        support.record_conversion(self.out, "ppocr", ocr.UPSTREAM, files)
        checks, reference = reports(["ko", "vertical-zh", "en", "real-a"])
        return lambda pack, det=None: ocr.assemble(self.out, pack, self.license, self.report("ocr", checks),
                                                   self.report("reference", reference), det)

    def test_inventory_uses_only_staged_files_and_never_an_input_as_the_pack(self):
        for module in (formula, ocr, vlm):
            with self.subTest(module=module.__name__):
                destination = self.pack / module.__name__
                destination.mkdir()
                (destination / "stray").touch()
                build = self.builder(module)
                before = sorted(self.out.rglob("*"))
                with self.assertRaises(ValueError):
                    build(self.out)
                self.assertEqual(before, sorted(self.out.rglob("*")))
                build(destination)
                self.assertTrue((destination / "stray").exists())
                files = json.loads((self.out / "files.json").read_text())
                intended = sorted(p for p in destination.rglob("*") if p.is_file() and p.name != "stray")
                self.assertEqual(files, [{"path": str(p.relative_to(destination)), "size": p.stat().st_size,
                                          "sha256": hashlib.sha256(p.read_bytes()).hexdigest()} for p in intended])
                self.assertTrue((destination / "LICENSE.txt").read_text().endswith("License fixture"))
                if module is formula:
                    self.assertIn("partial corpus", (destination / "README.md").read_text())
                    self.assertNotIn("40 formulas", (destination / "README.md").read_text())
                if module is ocr:
                    self.assertIn("4 OhMyShot OCR benchmark cases, including 1", (destination / "README.md").read_text())

    def test_source_aliases_containment_and_compiled_pack(self):
        alias = self.root / "alias"
        alias.symlink_to(self.out)
        build = self.builder(ocr)
        destinations = [alias, self.out / "rec.mlpackage" / "nested"]
        if (self.root / "OUT").exists():
            destinations.extend([self.root / "OUT", self.root / "OUT" / "REC.mlpackage" / "nested"])
        for dest in destinations:
            with self.assertRaises(ValueError):
                build(dest)
        build(self.pack)
        with self.assertRaises(ValueError):
            build(self.pack, self.pack)
        build(self.root / "second", self.pack)
        (self.pack / "Compiled").mkdir()
        with self.assertRaises(ValueError):
            build(self.pack)
        vlm_build = self.builder(vlm)
        other = self.root / "other"
        vlm_build(other)
        with self.assertRaises(ValueError):
            vlm_build(other, other / "layout.mlpackage")
        self.assertTrue((other / "layout.mlpackage/Data/com.apple.CoreML/weights/weight.bin").exists())

    def test_failed_commit_and_missing_source_keep_previous_pack_and_inventory(self):
        build = self.builder(ocr)
        manifest = self.out / "files.json"
        manifest.write_text("previous")
        previous = self.pack / "config.json"
        previous.write_text("previous")
        replace = os.replace

        def fail_rename(source, target):
            if target == manifest and not source.parent.name.startswith(".previous-"):
                raise OSError("simulated final rename failure")
            replace(source, target)

        with patch("os.replace", side_effect=fail_rename), self.assertRaises(OSError):
            build(self.pack)
        self.assertEqual(manifest.read_text(), "previous")
        self.assertEqual(list(self.pack.iterdir()), [previous])
        (self.out / "head.bin").write_text("changed")
        with self.assertRaisesRegex(ValueError, "changed"):
            build(self.pack)
        (self.out / "head.bin").unlink()
        with self.assertRaises(ValueError):
            build(self.pack)
        self.assertEqual(previous.read_text(), "previous")

    def test_layout_pages_keep_documents_and_failed_render_keeps_old_pngs(self):
        originals = ["paper.tex", "paper.pdf", "paper.log", "paper.aux", "notes.html", "web-light.html"]
        pictures = [name + ".png" for name in (*layout_pages.PAGES, "paper")]
        for name in originals + pictures:
            (self.out / name).write_text("original")

        def render_stub(args, **kwargs):
            if args[0] == layout_pages.CHROME:
                path = Path(next(arg for arg in args if arg.startswith("--screenshot=")).split("=", 1)[1])
                self.assertNotEqual(path.parent, self.out)
                path.write_text("new")
            elif args[0] == "xelatex" and fail:
                raise subprocess.CalledProcessError(1, args)
            else:
                (Path(kwargs["cwd"]) / "paper.png").write_text("new")

        with patch.object(layout_pages.subprocess, "run", side_effect=render_stub):
            for fail in (True, False):
                with self.assertRaises(subprocess.CalledProcessError) if fail else contextlib.nullcontext():
                    layout_pages.main(self.out)
                self.assertEqual(set(p.name for p in self.out.iterdir()), set(originals + pictures))
                for name in originals + pictures:
                    self.assertEqual((self.out / name).read_text(), "original" if fail or name in originals else "new")

    def test_truth_is_required_but_may_be_empty(self):
        (self.out / "a.png").touch()
        ppocr = Mock(assemble=lambda _: "", content_cer=lambda text, truth: 0)
        reader = Mock(return_value=[], widest_line=0)
        with patch.dict(sys.modules, {"ppocr": ppocr, "cv2": Mock()}), patch.object(ocr, "Reader", return_value=reader):
            with self.assertRaises(FileNotFoundError):
                ocr.check(None, self.out, self.root / "results")
            (self.out / "a.truth.txt").touch()
            ocr.check(None, self.out, self.root / "results")
            self.assertEqual(json.loads((self.root / "results").read_text())["cases"][0]["cer"], 0)

    def test_formula_check_scores_the_render_separately_from_the_tokens(self):
        prediction = formula.tidy(dict(render.load())["f03"].replace(r"\frac", r"\tfrac"))
        reader = Mock(tokens=[], return_value=([], False, prediction))
        output = self.root / "checked"
        with patch.dict(sys.modules, {"PIL": Mock()}), patch.object(formula, "Reader", return_value=reader), \
                patch.object(formula, "decode", return_value=prediction), patch.object(render, "render_key", side_effect=lambda tex: tex):
            with self.assertRaisesRegex(ValueError, "at least one picture"):
                formula.check(None, None, self.out, output)
            (self.out / "f03_s2.png").touch()
            formula.check(None, None, self.out, output)
            summary = json.loads(output.read_text())["variants"]["s2"]
            self.assertEqual((summary["ter"], summary["same"], summary["complete"]), (0, 0, False))

    def test_ordered_onnx_dictionary(self):
        path = self.out / "inference.yml"
        with patch.dict(sys.modules, {"yaml": Mock(safe_load=json.loads)}), patch.object(ocr, "CLASSES", 4), \
                patch.object(ocr, "CHARACTERS_SHA256", hashlib.sha256("文\nA\n".encode()).hexdigest()):
            for entries in (["A"], ["A", "文"], ["文", "A"]):
                path.write_text(json.dumps({"PostProcess": {"character_dict": entries}}))
                if entries[0] == "A":
                    with self.assertRaises(ValueError):
                        ocr.character_list(self.out)
                else:
                    self.assertEqual(ocr.character_list(self.out), "文\nA\n")

    def test_lab_exact_drop_and_range_resume_in_memory(self):
        for cutoff in (1, 65536, 65537, 1048575):
            with patch.object(http.server, "ThreadingHTTPServer"), patch.object(
                    sys, "argv", ["lab-server", "--mb", "1", "--rate", "0", "--drop-after", str(cutoff)]):
                lab = runpy.run_path(str(PACKS / "lab-server.py"))
            request = Mock(path="/files/weights/model.bin", headers={}, wfile=io.BytesIO())
            lab["Handler"].do_GET(request)
            first = request.wfile.getvalue()
            self.assertEqual(len(first), cutoff)
            request.connection.shutdown.assert_called_once()
            request.headers, request.wfile = {"Range": f"bytes={cutoff}-"}, io.BytesIO()
            lab["Handler"].do_GET(request)
            request.send_response.assert_called_with(206)
            self.assertEqual(first + request.wfile.getvalue(), lab["files"]["weights/model.bin"])


class ScoreTests(unittest.TestCase):
    def test_macro_cleanup_and_tokens(self):
        self.assertEqual(formula.tidy(r"\mathrm {\alpha x} y"), r"\mathrm{\alpha x}y")
        for text, expected in (("{}", []), ("x{}", ["x"]), ("x{}{}", ["x"]), ("x^{2}", ["x", "^", "2"])):
            self.assertEqual(score.tokens(text), expected)

    def test_render_uses_pixels_even_when_normalized_tokens_agree(self):
        truth = dict(render.load())
        with patch.object(render, "render_key", side_effect=lambda tex: None if tex == "invalid" else tex):
            for fid, before, after in (("f01", "=", r"= \quad"), ("f03", r"\frac", r"\tfrac")):
                alt = truth[fid].replace(before, after)
                self.assertEqual(score.tokens(truth[fid]), score.tokens(alt))
                self.assertFalse(score.same_render(truth[fid], alt, {}))
                self.assertTrue(score.same_render(truth[fid], truth[fid], {}))
            self.assertIsNone(score.same_render("x", "invalid", {}))
            with self.assertRaises(ValueError):
                score.same_render("invalid", "invalid", {})
        with patch.object(render, "render_key", side_effect=FileNotFoundError("xelatex")), self.assertRaises(FileNotFoundError):
            score.same_render("x", "x", {})

    def test_formula_coverage_is_by_id(self):
        cases = [formula_case(name + "_s2") for name, _ in render.load()]
        self.assertTrue(formula.variant_scores(cases)["s2"]["complete"])
        self.assertFalse(formula.variant_scores(cases[:-1])["s2"]["complete"])
        for invalid in ([], cases[:-1] + cases[:1], [formula_case("f99_s1")]):
            with self.assertRaises(ValueError):
                formula.variant_scores(invalid)

    def test_duplicate_layout_boxes_and_overlapping_references(self):
        def box(x, kind="display"):
            return kind, 1, [x, 0, x + 10, 10]

        for want, got, missed, extra in [([], [], 0, 0), ([box(0)] * 2, [box(0)], 1, 0),
                                         ([box(0)], [box(0)] * 2, 0, 1), ([box(0)], [box(0, "inline")], 1, 1),
                                         ([box(0), box(2)], [box(0), box(-3)], 0, 0)]:
            result = formula.layout_summary([{"transformers": want, "coreml": got}])
            self.assertEqual((result["missed"], result["extra"]), (missed, extra))
            if not want:
                self.assertIsNone(result["worstIoU"])
        with self.assertRaises(ValueError):
            formula.check_layout(None, None, None, [])

    def test_ocr_compares_the_same_ids_and_shipping_configuration(self):
        names = ["ko", "vertical-zh"] + [f"synthetic-{i}" for i in range(32)]
        checked, reference = reports(names)
        result = ocr.comparison(checked, reference)
        self.assertEqual((result["total"], result["real"], result["count"]), (34, 0, 32))
        for invalid in (dict(checked, limit=64), dict(checked, widths=[160]), dict(checked, shapes=[]),
                        dict(checked, cases=checked["cases"][:-1]), dict(checked, cases=checked["cases"] * 2)):
            with self.assertRaises(ValueError):
                ocr.comparison(invalid, reference)
        with self.assertRaises(ValueError):
            ocr.comparison(checked, dict(reference, variant="enum"))
        with self.assertRaises(ValueError):
            ocr.comparison(checked, reports(names[:-1] + ["unrelated"])[1])


if __name__ == "__main__":
    unittest.main()
