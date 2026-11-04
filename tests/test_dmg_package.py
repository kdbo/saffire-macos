import contextlib
import io
import datetime
import hashlib
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import package_dmg as package


class CombinedPackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.installer = self.root / package.INSTALLER
        self.panel = self.root / package.PANEL
        self.driver = self.installer / package.DRIVER_REL
        for app, bundle, executable in [(self.installer, 'be.kdbo.saffire', 'Saffire Driver Installer'),
                                        (self.panel, 'be.kdbo.saffire.controlpanel', 'Saffire Control Panel')]:
            (app / 'Contents').mkdir(parents=True)
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(dict(
                CFBundleIdentifier=bundle, CFBundleVersion='1027', CFBundleExecutable=executable)))
        self.driver.mkdir(parents=True)
        self.write_driver('1027')

    def write_driver(self, build):
        (self.driver / 'Info.plist').write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=package.DRIVER, CFBundleVersion=build)))

    def test_combined_build_accepts_universal_apps_and_arm64_driver(self):
        with mock.patch.object(package.subprocess, 'check_output', return_value='x86_64 arm64'):
            self.assertEqual(package.validate_bundles(self.installer, self.panel, 1027), self.driver)

    def test_rejects_preview_slice_even_when_arm64_is_present(self):
        with mock.patch.object(package.subprocess, 'check_output', return_value='x86_64 arm64 arm64e'):
            with self.assertRaisesRegex(ValueError, 'must not contain arm64e'):
                package.validate_bundles(self.installer, self.panel, 1027)

    def test_rejects_mismatched_driver_version_and_wrong_silicon_architecture(self):
        with mock.patch.object(package.subprocess, 'check_output',
                side_effect=lambda cmd, **kw: 'x86_64 arm64e' if cmd[-1].endswith(package.DRIVER) else 'x86_64 arm64'):
            with self.assertRaisesRegex(ValueError, 'arm64'):
                package.validate_bundles(self.installer, self.panel, 1027)
            self.write_driver('1026')
            with self.assertRaisesRegex(ValueError, 'build number differs'):
                package.validate_bundles(self.installer, self.panel, 1027)

    def test_rejects_asfw_diagnostics_host_and_extra_extension(self):
        host = self.installer / 'Contents/Info.plist'
        data = plistlib.loads(host.read_bytes()); data['CFBundleExecutable'] = 'ASFW'
        host.write_bytes(plistlib.dumps(data))
        with mock.patch.object(package.subprocess, 'check_output', return_value='x86_64 arm64'):
            with self.assertRaisesRegex(ValueError, 'minimal installer'):
                package.validate_bundles(self.installer, self.panel, 1027)
        data['CFBundleExecutable'] = 'Saffire Driver Installer';host.write_bytes(plistlib.dumps(data))
        (self.driver.parent / 'extra.dext').mkdir()
        with mock.patch.object(package.subprocess, 'check_output', return_value='x86_64 arm64'):
            with self.assertRaisesRegex(ValueError, 'exactly the Saffire driver'):
                package.validate_bundles(self.installer, self.panel, 1027)

    def test_marketing_version_must_match_the_beta_base_for_all_three_bundles(self):
        for path in (self.installer / 'Contents/Info.plist', self.panel / 'Contents/Info.plist', self.driver / 'Info.plist'):
            data = plistlib.loads(path.read_bytes()); data['CFBundleShortVersionString'] = '0.3.0'
            path.write_bytes(plistlib.dumps(data))
        policy = dict(marketing_version='0.3.0')
        with mock.patch.object(package.subprocess, 'check_output', return_value='x86_64 arm64'):
            package.validate_bundles(self.installer, self.panel, 1027, policy)
            data = plistlib.loads((self.driver / 'Info.plist').read_bytes())
            data['CFBundleShortVersionString'] = '0.3.1'
            (self.driver / 'Info.plist').write_bytes(plistlib.dumps(data))
            with self.assertRaisesRegex(ValueError, 'marketing version differs'):
                package.validate_bundles(self.installer, self.panel, 1027, policy)

    def test_three_profiles_must_authorize_a_common_test_mac(self):
        config = dict(team_id='63NB2F4S55', signing_identity=hashlib.sha1(b'certificate').hexdigest().upper())
        profiles = []
        for bundle, ent in [('be.kdbo.saffire', 'SaffireDriverInstaller/Installer.entitlements'),
                            (package.DRIVER, 'ASFWDriver/ASFWDriver.entitlements'),
                            ('be.kdbo.saffire.controlpanel', 'SaffireControlPanel/ControlPanel.entitlements')]:
            profiles.append(dict(ExpirationDate=datetime.datetime(2100, 1, 1),
                TeamIdentifier=['63NB2F4S55'], DeveloperCertificates=[b'certificate'],
                ProvisionedDevices=['m4'], Entitlements=plistlib.loads(
                    (package.ROOT / 'driver-source' / ent).read_bytes())))
        with mock.patch.object(package, 'decode', side_effect=profiles):
            package.validate_profiles(['installer', 'driver', 'panel'], config)
        profiles[-1]['ProvisionedDevices'] = ['different-mac']
        with mock.patch.object(package, 'decode', side_effect=profiles):
            with self.assertRaisesRegex(ValueError, 'share no registered test Mac'):
                package.validate_profiles(['installer', 'driver', 'panel'], config)

    def test_fingerprint_detects_changed_bytes_and_symlink_destination(self):
        directory = self.root / 'app';directory.mkdir()
        binary = directory / 'binary';binary.write_bytes(b'original')
        shortcut = directory / 'shortcut';shortcut.symlink_to('binary')
        before = package.fingerprint(directory)
        binary.write_bytes(b'changed')
        self.assertNotEqual(before, package.fingerprint(directory))
        binary.write_bytes(b'original');shortcut.unlink();shortcut.symlink_to('other')
        self.assertNotEqual(before, package.fingerprint(directory))

    def test_source_archives_are_rejected_before_creating_an_image(self):
        stage = self.root / 'image'
        stage.mkdir()
        for name in (package.INSTALLER, package.PANEL):
            (stage / name).mkdir()
        for name in ('READ-ME.txt', 'SOURCE-SHA256.json'):
            (stage / name).write_text('metadata only')
        (stage / 'Applications').symlink_to('/Applications', target_is_directory=True)
        package.validate_image_payload(stage)
        for extra in ('Source.tar.gz', 'driver-source', 'saffire-source.zip'):
            with self.subTest(extra=extra):
                unexpected = stage / extra
                unexpected.write_bytes(b'source fixture')
                with mock.patch.object(package, 'run') as run:
                    with self.assertRaisesRegex(ValueError, 'source archives are not distributed'):
                        package.create_image(stage, self.root / 'not-created.dmg', 1033,
                                             dict(version='0.1.0-beta4'))
                    run.assert_not_called()
                unexpected.unlink()


    def test_mismatched_pinned_build_stops_before_bundle_validation(self):
        arguments = ['package', '--installer', 'missing.app', '--panel', 'missing-panel.app', '--build', '1030', '--ui-preview']
        with mock.patch.object(sys, 'argv', arguments), mock.patch.object(package, 'release_info', return_value=dict(version='0.1.0-beta2', build=1031)), mock.patch.object(package, 'validate_bundles') as validate, contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                package.main()
            self.assertEqual(error.exception.code, 2)
            validate.assert_not_called()


if __name__ == '__main__':
    unittest.main()
