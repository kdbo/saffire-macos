"""Run the pinned driver's present/missing-runtime restoration regression test."""
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(platform.system() == 'Darwin' and shutil.which('xcrun'), 'Requires Darwin dyld')
class OptionalStreamRestorationTests(unittest.TestCase):
    def test_runtime_with_and_without_optional_method(self):
        test = ROOT / 'driver-source/tests/compatibility/test_optional_audio_restoration.py'
        result = subprocess.run([sys.executable, str(test)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
