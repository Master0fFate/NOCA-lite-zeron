"""Black-box checks for bin/noca-lite-image, confined to a temporary directory."""
import base64
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import time
import unittest

HERE = Path(__file__).resolve().parent
HELPER = HERE.parent / "bin" / "noca-lite-image"
PNG = re.search(rb'screenshot="(iVBORw[^"]+)"', (HERE / "fixtures" / "controller.luau").read_bytes())[1]


class ImageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.folder = self.tmp / ("noca-lite-" + str(os.getuid()))

    def call(self, *args, data=b"", success=False):
        result = subprocess.run([str(HELPER), *args], env=dict(os.environ, TMPDIR=str(self.tmp)),
                                input=data, capture_output=True, timeout=8)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        if not success:
            self.assertEqual(result.stdout, b"")
            self.assertEqual(result.stderr, b"Cannot publish this PNG.\n")
        return result.stdout.strip().decode()

    def test_roundtrip(self):
        image = Path(self.call(data=PNG, success=True))
        self.assertEqual(image.parent, self.folder)
        self.assertRegex(image.name, r"^[0-9a-f]{32}\.png$")
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(image.stat().st_mode), 0o600)
        self.assertEqual(image.read_bytes(), base64.b64decode(PNG))
        self.assertNotEqual(self.call(data=PNG, success=True), str(image))

    def test_invalid_images_and_paths(self):
        for data in (b"", b"bad", b"!", base64.b64encode(b"fake"), PNG[:-8],
                     base64.b64encode(base64.b64decode(PNG) + b"bad"), b"A"*12_000_001):
            self.call(data=data)
        self.call(str(self.tmp / "dest.png"), data=PNG)
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_refuse_shared_folder(self):
        self.folder.mkdir()
        self.folder.chmod(0o755)
        self.call(data=PNG)
        self.assertFalse(list(self.folder.iterdir()))

    def test_refuse_redirect(self):
        self.folder.symlink_to(self.tmp, target_is_directory=True)
        self.call(data=PNG)
        self.assertEqual(list(self.tmp.iterdir()), [self.folder])

    def test_cleanup(self):
        old = Path(self.call(data=PNG, success=True))
        keep = Path(self.call(data=PNG, success=True))
        other = self.folder / "other.png"
        other.write_bytes(b"untouched")
        redirect = self.folder / ("f" * 32 + ".png")
        redirect.symlink_to(other)
        for file in (old, other, redirect):
            os.utime(file, (time.time()-95,)*2, follow_symlinks=False)
        self.call("--expire", success=True)
        self.assertFalse(old.exists())
        self.assertTrue(keep.exists() and redirect.is_symlink())
        self.assertEqual(other.read_bytes(), b"untouched")


if __name__ == "__main__":
    unittest.main()
