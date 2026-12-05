"""UI artifact regression tests; no GUI interaction or toolkit download required."""
import importlib.util
import io
from pathlib import Path
import plistlib
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


runner = load("ui_spike")
prepare = load("prepare_ui_native")


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.storage = tempfile.TemporaryDirectory()
        self.addCleanup(self.storage.cleanup)
        self.root = Path(self.storage.name)
        (self.root / "zig-out/bin").mkdir(parents=True)
        (self.root / "zig-out/bin/ui-spike").write_bytes(b"fixture executable")
        (self.root / "src/ui/spike").mkdir(parents=True)
        (self.root / "src/ui/spike/web.html").write_text("<html>fixture</html>\n")
        self.out = self.root / "zig-out/ui-spike"

    def make_bundle(self, candidate, small=False):
        def check_bundle_metadata(command, *, check):
            self.assertTrue(check)
            self.assertTrue((Path(command[-1]) / "Contents/Info.plist").is_file())

        with (patch.object(runner, "ROOT", self.root), patch.object(runner, "OUT", self.out),
              patch.object(runner.subprocess, "run", side_effect=check_bundle_metadata) as process):
            result = runner.bundle(candidate, small)
        self.assertEqual([call.args[0] for call in process.call_args_list], [
            ["codesign", "--force", "--sign", "-", str(result)],
            ["codesign", "--verify", "--deep", "--strict", str(result)],
        ])
        return result

    def test_bundle_launch_identity_and_small_fixture_are_explicit(self):
        large = self.make_bundle("webview")
        small = self.make_bundle("webview", True)
        with (small / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        self.assertEqual(info["ZigideSpikeCandidate"], "webview")
        self.assertTrue(info["ZigideSpikeInputFixture"])
        self.assertNotEqual(large, small)
        self.assertTrue((small / "Contents/Resources/web.html").is_file())

    def test_native_system_bundle_does_not_include_web_surface(self):
        app = self.make_bundle("appkit")
        self.assertFalse((app / "Contents/Resources/web.html").exists())
        self.assertEqual((app / "Contents/MacOS/ui-spike").read_bytes(), b"fixture executable")

    def test_missing_executable_fails_before_bundle_is_claimed(self):
        with patch.object(runner, "ROOT", self.root), patch.object(runner, "OUT", self.out):
            with self.assertRaises(RuntimeError):
                runner.bundle("dvui")


class ExtractionTests(unittest.TestCase):
    def test_escape_and_link_entries_are_rejected(self):
        for name, kind in (("../escape", tarfile.REGTYPE), ("link", tarfile.SYMTYPE)):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as storage:
                root = Path(storage)
                archive = root / "package.tar.gz"
                with tarfile.open(archive, "w:gz") as stream:
                    entry = tarfile.TarInfo(name)
                    entry.type = kind
                    entry.linkname = "../escape"
                    stream.addfile(entry)
                with self.assertRaises(ValueError):
                    prepare.extract_checked(archive, root / "output")
                self.assertFalse((root / "escape").exists())

    def test_fetch_archive_prefix_is_removed(self):
        with tempfile.TemporaryDirectory() as storage:
            root = Path(storage)
            archive = root / "package.tar.gz"
            with tarfile.open(archive, "w:gz") as stream:
                entry = tarfile.TarInfo("hash-id/build.zig")
                entry.size = 4
                stream.addfile(entry, io.BytesIO(b"test"))
            prepare.extract_checked(archive, root / "output", prefix="hash-id")
            self.assertEqual((root / "output/build.zig").read_bytes(), b"test")
            self.assertFalse((root / "output/hash-id").exists())

    def test_unexpected_fetch_archive_prefix_is_rejected(self):
        with tempfile.TemporaryDirectory() as storage:
            root = Path(storage)
            archive = root / "package.tar.gz"
            with tarfile.open(archive, "w:gz") as stream:
                stream.addfile(tarfile.TarInfo("unexpected/file"))
            with self.assertRaises(ValueError):
                prepare.extract_checked(archive, root / "output", prefix="hash-id")

    def test_contained_regular_file_is_extracted(self):
        with tempfile.TemporaryDirectory() as storage:
            root = Path(storage)
            archive = root / "package.tar.gz"
            with tarfile.open(archive, "w:gz") as stream:
                entry = tarfile.TarInfo("src/file")
                entry.size = 4
                stream.addfile(entry, io.BytesIO(b"test"))
            prepare.extract_checked(archive, root / "output")
            self.assertEqual((root / "output/src/file").read_bytes(), b"test")


if __name__ == "__main__":
    unittest.main()
