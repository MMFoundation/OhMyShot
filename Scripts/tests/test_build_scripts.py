import contextlib
import io
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


class BuildScriptTests(unittest.TestCase):
    def test_only_the_requested_executable_can_be_returned_to_the_launcher(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            scripts = root / "Scripts"
            scripts.mkdir()
            shutil.copyfile(ROOT / "Scripts/build.sh", scripts / "build.sh")
            for name in ("bootstrap.sh", "xattr", "xcodebuild"):
                fake = scripts / name
                fake.write_text("#!/bin/sh\n" + (
                    'if [ "$1" = -showComponent ]; then echo "Status: installed"; else echo "build log"; fi\n'
                    if name == "xcodebuild" else "exit 0\n"
                ))
                fake.chmod(0o755)
            for name in ("pack-mlx-kernels.py", "compact-frameworks.py"):
                (scripts / name).touch()
            for configuration, expected, stale in (("Debug", "OhMyShot Dev", "OhMyShot"), ("Release", "OhMyShot", "OhMyShot Dev")):
                products = Path("build/Build/Products") / configuration
                def build():
                    return subprocess.run(
                        ["/bin/sh", "Scripts/build.sh", configuration], cwd=root,
                        env={**os.environ, "PATH": f"{scripts}:{os.environ['PATH']}"},
                        text=True, capture_output=True, check=False,
                    )
                for name in (stale, expected):
                    binary = root / products / f"{name}.app/Contents/MacOS" / name
                    binary.parent.mkdir(parents=True)
                    binary.touch(mode=0o755)
                    result = build()
                    if name == stale:
                        self.assertNotEqual(result.returncode, 0)
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(result.stdout.splitlines()[-1], str(products / f"{expected}.app"))
                        self.assertNotIn(f"{stale}.app", result.stdout)

    def test_acknowledgments_check_never_writes_and_refresh_changes_only_stale_output(self):
        main = runpy.run_path(str(ROOT / "Scripts/acknowledgments.py"))["main"]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            output = root / "notice.md"
            with patch.dict(main.__globals__, ROOT=root, OUTPUT=output, document=lambda _: "new"), \
                    contextlib.redirect_stdout(io.StringIO()):
                for current in (None, "old", "new"):
                    if current is not None:
                        output.write_text(current)
                    with patch.object(sys, "argv", ["acknowledgments.py", "--check"]):
                        if current == "new":
                            main()
                        else:
                            with self.assertRaisesRegex(SystemExit, "isn't up to date"):
                                main()
                    self.assertEqual(output.read_text() if output.exists() else None, current)
                    with patch.object(sys, "argv", ["acknowledgments.py"]):
                        main()
                        self.assertEqual(output.read_text(), "new")
                        with patch.object(Path, "write_text", side_effect=AssertionError("Unnecessary rewrite")):
                            main()
