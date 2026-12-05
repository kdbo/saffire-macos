import json
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from release_version import release_info, diagnostic_info


class ReleaseVersionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name); (self.root / 'config').mkdir()

    def read(self, version, channel='beta', build=1030):
        (self.root / 'config/release.json').write_text(json.dumps(dict(version=version, build=build, channel=channel)))
        return release_info(self.root)

    def test_beta_is_preserved_and_apple_marketing_version_is_numeric(self):
        result = self.read('0.03.00-beta02')
        self.assertEqual(result['version'], '0.03.00-beta02')
        self.assertEqual(result['marketing_version'], '0.3.0')
        self.assertEqual(result['artifact_name'], 'Safwire-0.03.00-beta02.dmg')
        self.assertEqual(result['build'], 1030)

    def test_single_digit_and_padded_beta_versions_are_allowed(self):
        for version, numeric in [('0.0.1-beta1', '0.0.1'), ('0.1.0-beta1', '0.1.0'),
                                 ('0.03.00-beta02', '0.3.0'), ('1.12.345-beta100', '1.12.345')]:
            with self.subTest(version=version):
                result = self.read(version)
                self.assertEqual(result['version'], version)
                self.assertEqual(result['marketing_version'], numeric)

    def test_stable_rc_and_invalid_beta_versions_are_rejected(self):
        for value in ('0.1.0', '0.1.0-rc1', '0.1.0rc1', '0.1-beta1', '0.1.0-beta', '0.1.0-beta0', '0.1.0-beta-1'):
            with self.subTest(version=value), self.assertRaisesRegex(ValueError, 'Only beta releases'):
                self.read(value)
        with self.assertRaises(ValueError): self.read('0.1.0-beta1', channel='stable')

    def test_build_number_is_required_and_must_be_an_integer(self):
        for value in (None, True, '1030', 0, 10000):
            with self.subTest(build=value), self.assertRaisesRegex(ValueError, 'pin an integer build'):
                self.read('0.1.0-beta1', build=value)
        self.assertEqual(self.read('0.1.0-beta1')['build'], 1030)

    def test_driver_diagnostics_include_the_same_version_build_pair(self):
        result = self.read('0.1.0-beta1', build=1030)
        self.assertEqual(result['driver_version'], '0.1.0-beta1+build.1030')
        with self.assertRaisesRegex(ValueError, 'driver version field'):
            self.read('12345678901234567890.1.0-beta1')

    def test_diagnostics_keep_beta_with_an_independent_build(self):
        self.read('0.1.0-beta22', build=1051)
        original = (self.root / 'config/release.json').read_bytes()
        result = diagnostic_info(1052, self.root)
        self.assertEqual(result['version'], '0.1.0-beta22')
        self.assertEqual(result['marketing_version'], '0.1.0')
        self.assertEqual(result['driver_version'], '0.1.0-beta22+build.1052')
        self.assertEqual(result['artifact_name'], 'Saffire-development-1052.zip')
        self.assertEqual(release_info(self.root)['build'], 1051)
        self.assertEqual((self.root / 'config/release.json').read_bytes(), original)

    def test_diagnostic_build_rejects_invalid_or_colliding_numbers(self):
        self.read('0.1.0-beta22', build=1051)
        for build in (None, True, '1052', 0, 10000, 1051):
            with self.subTest(build=build), self.assertRaises(ValueError):
                diagnostic_info(build, self.root)

    def test_diagnostic_package_rejects_dmg_build_before_building(self):
        root = Path(__file__).resolve().parents[1]
        result = subprocess.run([sys.executable, str(root / 'scripts/make_package.py'),
                                 '--build', str(release_info()['build']), '--check'],
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Diagnostic build must differ', result.stderr)
