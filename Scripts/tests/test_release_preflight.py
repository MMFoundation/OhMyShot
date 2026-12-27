"""Exercise release and disk-image checks without credentials, network, Xcode or an actual mount."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]


class ReleasePreflightTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(HOME=folder.name, TMPDIR=folder.name, GIT_CONFIG_NOSYSTEM="1",
                        PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        for sub in ("Config", "Scripts", "App"):
            (self.root / sub).mkdir()
        shutil.copyfile(SCRIPTS / "release.sh", self.root / "Scripts/release.sh")
        self.stub("curl", r'''
            while [ "$1" != -o ]; do shift; done
            cp feed.xml "$2"
            printf '%s' "$HTTP"
            exit "$NETWORK_EXIT"
        ''')
        self.stub("xcodebuild", "touch reached-build; exit 1")
        self.stub("security", """echo '1) ABC "Apple Development: Fixture"' """)
        self.stub("xcrun", "exit 0")
        self.stub("gh", "exit 1")
        self.git("init", "-q")
        self.metadata()
        self.feed(2, 8, 1)

    def stub(self, name, source):
        path = self.bin / name
        path.write_text("#!/bin/sh\nset -eu\n" + source)
        path.chmod(0o755)

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", *args],
                       cwd=self.root, env=self.env, check=True)

    def metadata(self, version="1.2.3", build="9", heading="1.2.3"):
        (self.root / "Config/Base.xcconfig").write_text(f"MARKETING_VERSION = {version}\nCURRENT_PROJECT_VERSION = {build}\n")
        (self.root / "CHANGELOG.md").write_text(f"## [Unreleased]\nNext\n## [{heading}] - 2026-12-01\nReleased\n")
        self.git("add", "App", "Scripts", "Config", "CHANGELOG.md")
        self.git("commit", "--allow-empty", "-qm", "Fixture")

    def feed(self, *builds):
        items = "".join(f"<item><sparkle:version>{n}</sparkle:version></item>" for n in builds)
        (self.root / "feed.xml").write_text(
            '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            f"<channel>{items}</channel></rss>"
        )

    def release(self, *args, http="200", network_exit="0"):
        return subprocess.run(["/bin/sh", "Scripts/release.sh", *args], cwd=self.root,
                              env=dict(self.env, HTTP=http, NETWORK_EXIT=network_exit, SPARKLE_KEY_FILE="missing"),
                              text=True, capture_output=True, timeout=10)

    def test_feed_history_is_never_silently_reset(self):
        self.assertEqual(self.release("--check").returncode, 0)
        for builds in [(), (7, 9), (10, 2), ("bad", 1)]:
            self.feed(*builds)
            self.assertNotEqual(self.release("--check").returncode, 0)
        for body in ("", "<rss><channel>"):
            (self.root / "feed.xml").write_text(body)
            self.assertNotEqual(self.release("--check", "--first-release").returncode, 0)
        self.assertNotEqual(self.release("--check", network_exit="28").returncode, 0)
        self.assertNotEqual(self.release("--check", http="404").returncode, 0)
        self.assertNotEqual(self.release("--check", "--first-release", http="503").returncode, 0)
        self.assertEqual(self.release("--check", "--first-release", http="404").returncode, 0)

    def test_only_untracked_build_inputs_prevent_preflight(self):
        (self.root / "picture.jpg").write_bytes(b"unrelated")
        self.assertEqual(self.release("--check").returncode, 0)
        (self.root / "App/Unexpected.swift").write_text("import AppKit\n")
        self.assertIn("App/Unexpected.swift", self.release("--check").stderr)
        self.assertIn("Metal Toolchain", self.release("--build-only").stderr)
        self.assertTrue((self.root / "reached-build").exists())

    def test_version_grammar_and_changelog_are_literal(self):
        for version, build in [("1.2", "9"), ("1.2.3", "0"), ("1.2.3", "09"), ("1.2.3", "x")]:
            self.metadata(version, build, version)
            self.assertNotEqual(self.release("--check").returncode, 0)
        self.metadata(heading="1a2b3")
        self.assertIn("CHANGELOG.md", self.release("--check").stderr)
        dry = self.release("--dry-run")
        self.assertIn("Unreleased", dry.stdout)
        self.assertIn("no Sparkle key", dry.stderr)
        self.assertFalse((self.root / "reached-build").exists())

    def test_detach_only_while_mounted(self):
        script = (SCRIPTS / "make-dmg.sh").read_text().replace("/usr/libexec/PlistBuddy", "PlistBuddy")
        script = script.replace(" /Applications ", ' "$HOME/FixtureApplications" ')
        (self.root / "Scripts/make-dmg.sh").write_text(script)
        resources = self.root / "Demo.app/Contents/Resources"
        resources.mkdir(parents=True)
        (resources / "AppIcon.icns").write_bytes(b"icon")
        self.stub("PlistBuddy", "echo 1.2.3")
        self.stub("codesign", "exit 0")
        self.stub("security", "exit 0")
        self.stub("ditto", 'cp -R "$1" "$2"')
        self.stub("xattr", '[ "$FAULT" != xattr ]')
        self.stub("hdiutil", r'''
            echo "$1" >> commands
            [ "$FAULT" != "$1" ] || exit 1
            case "$1" in
              attach)
                while [ "$1" != -mountpoint ]; do shift; done
                mkdir -p "$2/.background"
                if [ ! -L "$2/Applications" ]; then ln -s "$HOME/FixtureApplications" "$2/Applications"; fi
                for i in .DS_Store .background/background.tiff .VolumeIcon.icns; do echo ok > "$2/$i"; done ;;
              convert) while [ "$1" != -o ]; do shift; done; echo ok > "$2" ;;
            esac
        ''')
        for fault, expected in [("create", 0), ("attach", 0), ("xattr", 1), ("convert", 1), ("", 2)]:
            (self.root / "commands").write_text("")
            result = subprocess.run(["/bin/sh", "Scripts/make-dmg.sh", "Demo.app"], cwd=self.root,
                                    env=dict(self.env, FAULT=fault), text=True, capture_output=True, timeout=10)
            self.assertEqual(result.returncode == 0, not fault, result.stderr)
            self.assertEqual((self.root / "commands").read_text().splitlines().count("detach"), expected)
