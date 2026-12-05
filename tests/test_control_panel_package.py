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

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import package_control_panel as package


class ControlPanelPackageTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.app=Path(self.temp.name)/package.APP_NAME
        (self.app/'Contents').mkdir(parents=True)
        self.info=dict(CFBundleIdentifier=package.BUNDLE_ID,CFBundleVersion='1',CFBundleExecutable='Safwire Control Panel')
        self.write_info()

    def write_info(self):
        (self.app/'Contents/Info.plist').write_bytes(plistlib.dumps(self.info))

    def test_accepts_separate_universal_bundle(self):
        with mock.patch.object(package.subprocess,'check_output',return_value='x86_64 arm64'):
            self.assertEqual(package.validate_app(self.app,1)['CFBundleIdentifier'],package.BUNDLE_ID)

    def test_rejects_asfw_and_embedded_driver(self):
        self.info['CFBundleIdentifier']='be.kdbo.saffire';self.write_info()
        with self.assertRaisesRegex(ValueError,'standalone Control Panel'):package.validate_app(self.app,1)
        self.info['CFBundleIdentifier']=package.BUNDLE_ID;self.write_info()
        (self.app/'Contents/Library/SystemExtensions').mkdir(parents=True)
        with self.assertRaisesRegex(ValueError,'must not embed a driver'):package.validate_app(self.app,1)

    def test_rejects_wrong_version_and_single_architecture(self):
        with self.assertRaisesRegex(ValueError,'version differs'):package.validate_app(self.app,2)
        with mock.patch.object(package.subprocess,'check_output',return_value='arm64'):
            with self.assertRaisesRegex(ValueError,'Both Intel and Apple Silicon'):package.validate_app(self.app,1)

    def test_old_host_profile_does_not_authorize_standalone_identity(self):
        profile=dict(ExpirationDate=datetime.datetime(2100,1,1),TeamIdentifier=['TEAM'],
                     DeveloperCertificates=[],ProvisionedDevices=['test-device'],
                     Entitlements={'com.apple.application-identifier':'TEAM.be.kdbo.saffire'})
        config=dict(team_id='TEAM',signing_identity='NOT-A-REAL-CERTIFICATE')
        errors=package.audit(profile,{},package.BUNDLE_ID,config,datetime.datetime(2026,10,25))
        self.assertIn('Wrong application identifier',errors)

    def test_mismatched_pinned_build_stops_before_bundle_validation(self):
        arguments = ['package', '--app', 'missing.app', '--build', '1030', '--ui-preview']
        with mock.patch.object(sys, 'argv', arguments), mock.patch.object(package, 'release_info', return_value=dict(version='0.1.0-beta2', build=1031)), mock.patch.object(package, 'validate_app') as validate, contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                package.main()
            self.assertEqual(error.exception.code, 2)
            validate.assert_not_called()

    def test_developer_id_authorizes_standalone_without_registered_test_device(self):
        config = dict(team_id='63NB2F4S55', signing_identity=hashlib.sha1(b'certificate').hexdigest().upper())
        wanted = plistlib.loads((package.ROOT/'driver-source/SaffireControlPanel/ControlPanel.entitlements').read_bytes())
        profile = dict(ExpirationDate=datetime.datetime(2100,1,1),TeamIdentifier=[config['team_id']],
                       DeveloperCertificates=[b'certificate'],ProvisionsAllDevices=True,Platform=['OSX'],
                       Entitlements=wanted)
        with mock.patch.object(package, 'decode', return_value=profile), \
             mock.patch.object(package.distribution_signing, 'require_identity') as identity:
            self.assertEqual(package.validate_profile(Path('panel.profile'), config, developer_id=True), wanted)
            identity.assert_called_once_with(config)
            with self.assertRaisesRegex(ValueError, 'No registered development devices'):
                package.validate_profile(Path('panel.profile'), config, developer_id=False)

    def test_developer_id_rejects_host_profile_before_using_private_key(self):
        config = dict(team_id='63NB2F4S55', signing_identity=hashlib.sha1(b'certificate').hexdigest().upper())
        profile = dict(ExpirationDate=datetime.datetime(2100,1,1),TeamIdentifier=[config['team_id']],
                       DeveloperCertificates=[b'certificate'],ProvisionsAllDevices=True,Platform=['OSX'],
                       Entitlements={'com.apple.application-identifier':'63NB2F4S55.be.kdbo.saffire'})
        with mock.patch.object(package, 'decode', return_value=profile), \
             mock.patch.object(package.distribution_signing, 'require_identity') as identity:
            with self.assertRaisesRegex(ValueError, 'Wrong application identifier'):
                package.validate_profile(Path('installer.profile'), config, developer_id=True)
            identity.assert_not_called()

    def test_developer_id_cannot_be_a_preview(self):
        arguments = ['package', '--app', 'missing.app', '--build', '1032', '--ui-preview', '--developer-id']
        with mock.patch.object(sys, 'argv', arguments), mock.patch.object(package, 'validate_app') as validate, \
             contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                package.main()
            self.assertEqual(error.exception.code, 2)
            validate.assert_not_called()
