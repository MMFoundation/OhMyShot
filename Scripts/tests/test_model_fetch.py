"""Offline model fetch fixtures, including partial downloads and commit failures."""
import hashlib
import io
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import urllib.error

TOOLS = Path(__file__).resolve().parents[2] / "Tools"
with patch.object(sys, "path", [str(TOOLS / "l3-spike"), str(TOOLS / "model-packs"), *sys.path]):
    import model_sources
    import pack_support
    import pfetch


class SourceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.dest = self.root / "model"
        self.repo = "PaddlePaddle/model"
        self.api = Mock()
        hub = patch.dict(sys.modules, {"huggingface_hub": SimpleNamespace(HfApi=lambda: self.api)})
        hub.start()
        self.addCleanup(hub.stop)
        curl = patch.object(model_sources.subprocess, "run", side_effect=self.curl)
        self.curl_calls = curl.start()
        self.addCleanup(curl.stop)

    def snapshot(self, version, config):
        self.sha = version * 40
        self.data = {"config.json": config, "model.safetensors": b"synthetic"}
        git = hashlib.sha1(f"blob {len(config)}\0".encode() + config).hexdigest()
        lfs = SimpleNamespace(sha256=hashlib.sha256(b"synthetic").hexdigest())
        self.api.model_info.return_value = SimpleNamespace(sha=self.sha, siblings=[
            SimpleNamespace(rfilename="config.json", size=len(config), blob_id=git, lfs=None),
            SimpleNamespace(rfilename="model.safetensors", size=9, lfs=lfs)])

    def curl(self, args, **kwargs):
        path = Path(args[args.index("-o") + 1])
        self.assertIn("/resolve/" + self.sha + "/", args[-1])
        path.write_bytes(self.data[path.name])
        return subprocess.CompletedProcess(args, 0, stdout="200")

    def test_equal_length_new_config_and_legacy_cache_revalidation(self):
        self.snapshot("a", b"old")
        self.dest.mkdir()
        for name, data in self.data.items():
            (self.dest / name).write_bytes(data)
        model_sources.fetch(self.repo, self.dest, self.sha)
        self.curl_calls.assert_not_called()
        self.assertEqual(pack_support.checked_source(self.root, "model", self.sha), self.dest)
        self.snapshot("b", b"new")
        model_sources.fetch(self.repo, self.dest, self.sha)
        self.assertEqual(self.curl_calls.call_count, 1)
        self.assertEqual((self.dest / "config.json").read_bytes(), b"new")
        self.assertEqual((self.dest / "REVISION").read_text(), f"{self.repo} {self.sha}\n")
        prefixed = self.dest.rename(self.root / "PaddlePaddle_model")
        self.assertEqual(pack_support.checked_source(self.root, "model", self.sha), prefixed)
        with self.assertRaises(ValueError):
            pack_support.checked_source(self.root, "model", "c" * 40)
        (prefixed / "config.json").write_bytes(b"old")
        with self.assertRaisesRegex(ValueError, "digest"):
            pack_support.checked_source(self.root, "model", self.sha)

    def test_bad_digest_exits_unsuccessfully_without_replacing_previous_snapshot(self):
        self.snapshot("a", b"old")
        model_sources.fetch(self.repo, self.dest)
        before = {p.name: p.read_bytes() for p in self.dest.iterdir()}
        self.snapshot("b", b"new")
        self.data["config.json"] = b"bad"
        with patch.object(sys, "argv", ["fetch", self.repo, str(self.dest), self.sha]), self.assertRaises(SystemExit) as error:
            runpy.run_path(str(TOOLS / "l3-spike/model_sources.py"), run_name="__main__")
        self.assertIn("BAD", str(error.exception))
        self.assertEqual({p.name: p.read_bytes() for p in self.dest.iterdir()}, before)
        self.snapshot("c", b"updated")
        model_sources.fetch(self.repo, self.dest)
        self.assertEqual((self.dest / "config.json").read_bytes(), b"updated")

    def test_curl_permanent_error_and_transient_retry(self):
        self.snapshot("a", b"new")
        self.curl_calls.side_effect = [subprocess.CompletedProcess(["curl"], 22, stdout="404")]
        with self.assertRaises(subprocess.CalledProcessError):
            model_sources.fetch(self.repo, self.dest)
        self.assertFalse(self.dest.exists())
        self.curl_calls.side_effect = None
        self.curl_calls.return_value = subprocess.CompletedProcess(["curl"], 28, stdout="000")
        with patch.object(model_sources.time, "sleep"), self.assertRaisesRegex(RuntimeError, "No progress"):
            model_sources.fetch(self.repo, self.dest)
        self.assertEqual(self.curl_calls.call_count, 6)


class ParallelTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dest = Path(folder.name).resolve() / "new folder" / "model"
        self.url = "https://example.invalid/model"
        self.data = b"0123456789abcdef"
        self.sha = hashlib.sha256(self.data).hexdigest()
        network = patch.object(pfetch.urllib.request, "urlopen", side_effect=self.response)
        self.requests = network.start()
        self.addCleanup(network.stop)
        delay = patch.object(pfetch.time, "sleep")
        delay.start()
        self.addCleanup(delay.stop)

    def response(self, request, **kwargs):
        start, end = map(int, request.headers["Range"].removeprefix("bytes=").split("-"))
        body = io.BytesIO(self.data[start:end + 1])
        body.status = 206
        body.headers = {"Content-Range": f"bytes {start}-{end}/{len(self.data)}"}
        return body

    def download(self, parts=3):
        return pfetch.download(self.url, self.dest, len(self.data), self.sha, parts)

    def test_existing_destination_is_verified_without_a_request(self):
        self.dest.parent.mkdir()
        self.dest.write_bytes(self.data)
        self.assertEqual(self.download(), 0)
        with self.assertRaises(ValueError):
            self.download(0)
        for wrong in (b"x" * len(self.data), self.data + b"extra"):
            self.dest.write_bytes(wrong)
            with self.assertRaises(ValueError):
                self.download()
            self.assertEqual(self.dest.read_bytes(), wrong)
        self.requests.assert_not_called()

    def test_changed_ranges_and_interrupted_join_preserve_the_prefix(self):
        self.dest.parent.mkdir()
        self.dest.write_bytes(self.data[:3])
        stale = self.dest.with_suffix(".part1")
        stale.write_bytes(b"stale")
        with patch.object(pfetch.os, "replace", side_effect=OSError("join failed")), self.assertRaises(OSError):
            self.download(2)
        self.assertEqual(self.dest.read_bytes(), self.data[:3])
        self.assertEqual(len(list(self.dest.parent.glob(".model.part-*"))), 2)
        self.download(4)
        self.assertEqual(self.dest.read_bytes(), self.data)
        self.assertEqual(stale.read_bytes(), b"stale")

    def test_rejects_ignored_misaligned_and_overlong_ranges(self):
        self.dest.parent.mkdir()
        self.dest.write_bytes(self.data[:3])
        for status, header in [(200, ""), (206, "bytes 0-15/16"), (206, "bytes 3-15/16")]:
            body = io.BytesIO(self.data)
            body.status, body.headers = status, {"Content-Range": header}
            self.requests.side_effect = [body]
            with self.assertRaises(ValueError):
                self.download(1)
            self.assertEqual(self.dest.read_bytes(), self.data[:3])

    def test_partial_read_resumes_and_checksum_failure_does_not_replace_destination(self):
        partial = io.BytesIO(self.data[:3])
        partial.status, partial.headers = 206, {"Content-Range": "bytes 0-15/16"}
        self.requests.side_effect = lambda req, **kw: partial if not partial.closed else self.response(req)
        self.assertEqual(self.download(1), len(self.data))
        self.assertEqual(self.requests.call_args[0][0].headers["Range"], "bytes=3-15")
        self.dest.write_bytes(b"bad")
        with self.assertRaisesRegex(ValueError, "BAD"):
            self.download(1)
        self.assertEqual(self.dest.read_bytes(), b"bad")

    def test_permanent_error_stops_and_empty_response_is_bounded(self):
        self.requests.side_effect = urllib.error.HTTPError(self.url, 404, "missing", {}, io.BytesIO())
        with self.assertRaises(urllib.error.HTTPError):
            self.download(1)
        self.requests.assert_called_once()

        def empty(request, **kwargs):
            response = self.response(request)
            response.seek(0, io.SEEK_END)
            return response

        self.requests.side_effect = empty
        with self.assertRaisesRegex(RuntimeError, "No progress"):
            self.download(1)
        self.assertEqual(self.requests.call_count, 6)
        self.assertFalse(self.dest.exists())

    def test_local_write_error_stops_before_any_request(self):
        with patch.object(Path, "open", side_effect=PermissionError("unwritable")), self.assertRaises(PermissionError):
            self.download(1)
        self.requests.assert_not_called()


if __name__ == "__main__":
    unittest.main()
