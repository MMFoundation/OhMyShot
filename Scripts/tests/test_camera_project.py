"""The camera is opt-in, uses one host identity per build and leaves standard signing intact."""
from copy import deepcopy
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("camera_project", ROOT / "Scripts/camera-project.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class CameraProjectTests(unittest.TestCase):
    def test_camera_capabilities_are_confined_to_the_optional_build(self):
        def entitlements(name):
            return plistlib.loads((ROOT / "Config" / f"{name}.entitlements").read_bytes())

        normal = entitlements("OhMyShot")
        host = entitlements("CameraHost")
        extension = entitlements("CameraExtension")
        install = "com.apple.developer.system-extension.install"
        groups = "com.apple.security.application-groups"
        self.assertNotIn(install, normal)
        self.assertEqual({key: host[key] for key in normal}, normal)
        self.assertTrue(host[install])
        self.assertEqual(set(extension), {groups, "com.apple.security.app-sandbox"})
        self.assertTrue(extension["com.apple.security.app-sandbox"])
        self.assertEqual(host[groups], ["$(TeamIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER).camera"])
        self.assertEqual(extension[groups], ["$(TeamIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)"])
        self.assertNotIn("CameraExtension", (ROOT / "project.yml").read_text())

    @unittest.skipUnless(shutil.which("xcodegen"), "Requires XcodeGen")
    def test_deriving_projects_preserves_the_original_and_pins_the_matching_filename(self):
        original = json.loads(subprocess.check_output(["xcodegen", "dump", "--type", "json", "--no-env"], cwd=ROOT))
        untouched = deepcopy(original)
        for configuration, suffix in (("Debug", ".dev"), ("Release", "")):
            with self.subTest(configuration=configuration):
                camera = builder.camera_project(original, configuration=configuration)
                self.assertEqual(original, untouched)
                self.assertEqual(camera["packages"], original["packages"])
                host = camera["targets"]["OhMyShot"]
                self.assertEqual(host["dependencies"][:-1], original["targets"]["OhMyShot"]["dependencies"])
                self.assertEqual(host["dependencies"][-1], {"target": "CameraExtension", "embed": True, "codeSign": True})
                self.assertEqual(host["settings"]["base"]["CODE_SIGN_ENTITLEMENTS"], "Config/CameraHost.entitlements")
                self.assertEqual(host["settings"]["base"]["OMS_UPDATE_FEED_URL"], "")
                target = camera["targets"]["CameraExtension"]
                self.assertEqual(target["type"], "system-extension")
                self.assertEqual(target["settings"]["base"]["OMS_HOST_BUNDLE_IDENTIFIER"],
                                 "$(OMS_BUNDLE_ID_PREFIX).ohmyshot" + suffix)
                check = builder.camera_project(original, check=True, configuration=configuration)
                self.assertEqual(check["targets"], {"CameraExtension": target})
                self.assertEqual(check["packages"], {})
                self.assertNotIn("postGenCommand", check["options"])

    def test_wrong_team_group_and_service_name_are_rejected(self):
        with TemporaryDirectory() as tmp:
            host = Path(tmp) / "Host.app"
            host_info = host / "Contents/Info.plist"
            host_info.parent.mkdir(parents=True)
            host_info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "org.example.host"}))
            camera = host / "Contents/Library/SystemExtensions/org.example.host.camera.systemextension"
            camera_info = camera / "Contents/Info.plist"
            camera_info.parent.mkdir(parents=True)
            name = "TEAM.org.example.host.camera"
            camera_info.write_bytes(plistlib.dumps({"CMIOExtension": {"CMIOExtensionMachServiceName": name}}))
            team = "com.apple.developer.team-identifier"
            groups = "com.apple.security.application-groups"
            app_signing = {team: "TEAM", groups: [name], "com.apple.developer.system-extension.install": True}
            camera_signing = {groups: [name], "com.apple.security.app-sandbox": True}
            teams = {str(host): "TEAM", str(camera): "TEAM"}

            def signature(command, **kwargs):
                if "--verbose=2" in command:
                    return f"TeamIdentifier={teams[command[-1]]}\n".encode()
                self.assertIn("--xml", command)
                return plistlib.dumps(app_signing if command[-1] == str(host) else camera_signing)

            with patch.object(builder.subprocess, "check_output", side_effect=signature):
                builder.verify_signed_host(host)
                with patch.dict(teams, {str(camera): "OTHER"}), self.assertRaises(ValueError):
                    builder.verify_signed_host(host)
                with patch.dict(app_signing, {groups: []}), self.assertRaises(ValueError):
                    builder.verify_signed_host(host)
                camera_info.write_bytes(plistlib.dumps({"CMIOExtension": {"CMIOExtensionMachServiceName": "other"}}))
                with self.assertRaises(ValueError):
                    builder.verify_signed_host(host)

    def test_release_profile_must_authorize_this_app_for_all_macs_and_cover_the_signer(self):
        team, app = "DT6YQU64FF", "io.github.fzlzjerry.ohmyshot"
        install = "com.apple.developer.system-extension.install"
        profile = {
            "TeamIdentifier": [team], "Platform": ["OSX"], "ProvisionsAllDevices": True,
            "Entitlements": {"com.apple.application-identifier": team + "." + app,
                             "com.apple.developer.team-identifier": team, install: True},
            "ExpirationDate": datetime(2030, 1, 1), "DeveloperCertificates": [b"other", b"signer"],
        }
        def validate(value):
            return builder.validate_profile(value, app, hashlib.sha1(b"signer").hexdigest().upper(),
                                            datetime(2028, 2, 1, tzinfo=timezone.utc))

        self.assertEqual(validate(profile), team)
        for key, value in [("TeamIdentifier", ["OTHER"]), ("Platform", ["iOS"]), ("ProvisionsAllDevices", False),
                           ("ExpirationDate", datetime(2027, 8, 1)), ("DeveloperCertificates", [b"other"]),
                           ("ProvisionedDevices", ["development-device"])]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                validate(dict(profile, **{key: value}))
        for key, value in [(install, False), ("com.apple.application-identifier", team + ".*"),
                           ("com.apple.developer.team-identifier", "OTHER"), ("com.apple.security.get-task-allow", True)]:
            changed = deepcopy(profile)
            changed["Entitlements"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                validate(changed)

    def test_release_host_and_camera_versions_and_permissions_match(self):
        identifier, team = "org.example.host", "TEAM"
        host = {"CFBundleIdentifier": identifier, "CFBundleVersion": "22", "CFBundleShortVersionString": "0.13.1"}
        camera = dict(host, CFBundleIdentifier=identifier + ".camera", OMSHostBundleIdentifier=identifier,
                      CFBundlePackageType="SYSX", NSSystemExtensionUsageDescription="Send Program to a call")
        builder.validate_pair(host, camera)
        for field in camera:
            with self.subTest(field=field), self.assertRaises(ValueError):
                builder.validate_pair(host, {**camera, field: ""})
        host_rights = builder.release_entitlements("CameraHost", identifier, team)
        extension_rights = builder.release_entitlements("CameraExtension", identifier + ".camera", team)
        group = "com.apple.security.application-groups"
        self.assertTrue(host_rights["com.apple.developer.system-extension.install"])
        self.assertEqual(host_rights[group], [team + "." + identifier + ".camera"])
        self.assertEqual(extension_rights, {group: host_rights[group], "com.apple.security.app-sandbox": True})
