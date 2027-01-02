"""Offline checks for J413 stage-2 comparisons."""
from pathlib import Path
import runpy
import tempfile
import unittest

inspect = runpy.run_path(str(Path(__file__).with_name("m2air-sleep-check.py")))["stage2_info"]


class Stage2(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.version = self.root / "chosen/asahi,m1n1-stage2-version"
        self.version.parent.mkdir()
        self.dtb = self.root / "dtbs/apple/t8112-j413.dtb"
        self.dtb.parent.mkdir(parents=True)
        self.dtb.write_bytes(b"fixture dtb")

    def test_compare_independently_of_esp_access(self):
        self.version.write_bytes(b"1.0.0b8\0")
        for version, mismatch in ((b"1.0.0b8", False), (b"1.0.0b23.1", True)):
            info = inspect(self.root, self.root, b"##aura_ver##" + version + b"\0fixture dtb")
            self.assertIs(info["stage2_version_mismatch"], mismatch)
            self.assertTrue(info["packaged_stage2_contains_dtb"][self.dtb.name])

    def test_missing_and_ambiguous(self):
        image = b"##aura_ver##b1\0##aura_ver##b2\0"
        self.assertIsNone(inspect(self.root, self.root, image)["live_stage2"])
        self.version.write_bytes(b"b3\0")
        info = inspect(self.root, self.root, image)
        self.assertIsNone(info["stage2_version_mismatch"])
        self.assertFalse(info["packaged_stage2_contains_dtb"][self.dtb.name])


if __name__ == "__main__":
    unittest.main()
