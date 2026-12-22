"""The source-build variant must leave ordinary dependencies and build steps intact."""
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("intel_project", ROOT / "Scripts/intel-project.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class IntelProjectTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("xcodegen"), "Requires XcodeGen")
    def test_only_the_optional_mlx_dependency_and_packing_step_are_removed(self):
        project = json.loads(subprocess.check_output(["xcodegen", "dump", "--type", "json", "--no-env"], cwd=ROOT))
        targets = project["targets"]
        app = targets["OhMyShot"]
        app["postBuildScripts"].append({"name": "Unrelated step"})
        packages = set(project["packages"])
        dependencies = list(app["dependencies"])
        intel = builder.intel_project(project)
        self.assertEqual(set(intel["packages"]), packages - {"OhMyShotVLM"})
        self.assertEqual(app["dependencies"], dependencies)
        self.assertEqual(app["postBuildScripts"], [{"name": "Unrelated step"}])
        self.assertEqual(app["settings"]["base"]["OMS_UPDATE_FEED_URL"], "")
        self.assertEqual({d["product"] for d in targets["TextReader"]["dependencies"]},
                         {"OMSRecognition", "OMSProcessSupport"})
        for target in targets.values():
            self.assertEqual(target["settings"]["base"]["ARCHS"], "x86_64")
            self.assertEqual(target["settings"]["base"]["ONLY_ACTIVE_ARCH"], "NO")
