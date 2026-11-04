import copy
import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import distribution_signing as signing
from check_profiles import audit


class DistributionProfileTests(unittest.TestCase):
    def setUp(self):
        self.config = json.loads((signing.ROOT / 'config/distribution.json').read_text())
        self.config['signing_identity'] = hashlib.sha1(b'certificate').hexdigest().upper()
        self.profiles = [dict(ExpirationDate=datetime.datetime(2100, 1, 1),
            TeamIdentifier=[self.config['team_id']], DeveloperCertificates=[b'certificate'],
            Platform=['OSX'], ProvisionsAllDevices=True,
            Entitlements=signing.entitlements(relative, self.config))
            for _, relative in signing.BUNDLES]

    def validate(self):
        with mock.patch.object(signing, 'decode', side_effect=self.profiles):
            signing.validate(['installer', 'driver', 'panel'], self.config)

    def test_developer_id_needs_no_registered_test_mac(self):
        self.validate()

    def test_development_profiles_and_debug_grants_cannot_be_distributed(self):
        self.profiles[0]['ProvisionsAllDevices'] = False
        self.profiles[0]['ProvisionedDevices'] = ['m4']
        with self.assertRaisesRegex(ValueError, 'distribution profile required'):
            self.validate()
        self.profiles[0]['ProvisionsAllDevices'] = True
        self.profiles[0].pop('ProvisionedDevices')
        self.profiles[0]['Entitlements']['get-task-allow'] = True
        with self.assertRaisesRegex(ValueError, 'Debugging entitlement'):
            self.validate()

    def test_development_pci_wildcard_is_not_distribution_authorization(self):
        self.profiles[1]['Entitlements']['com.apple.developer.driverkit.transport.pci'] = [
            {'IOPCIPrimaryMatch': '0xFFFFFFFF&0x00000000'}]
        with self.assertRaisesRegex(ValueError, 'insufficient grant'):
            self.validate()

    def test_missing_scsi_or_client_access_is_rejected(self):
        for index, key in [(1, 'com.apple.developer.driverkit.family.scsicontroller'),
                           (2, 'com.apple.developer.driverkit.userclient-access')]:
            original = copy.deepcopy(self.profiles)
            del self.profiles[index]['Entitlements'][key]
            with self.assertRaisesRegex(ValueError, 'insufficient grant'):
                self.validate()
            self.profiles = original

    def test_pci_grant_covers_agere_but_not_ti(self):
        signing.validate_hardware({'IOKitPersonalities': {'driver': {'IOPCIMatch': '0x590111c1'}}}, self.config)
        with self.assertRaisesRegex(ValueError, 'exceeds'):
            signing.validate_hardware({'IOKitPersonalities': {'driver': {'IOPCIMatch': '0x823f104c'}}}, self.config)

    def test_distribution_does_not_change_development_entitlements(self):
        original = plistlib.loads((signing.ROOT / 'driver-source' / signing.BUNDLES[1][1]).read_bytes())
        self.assertEqual(original['com.apple.developer.driverkit.transport.pci'],
                         [{'IOPCIPrimaryMatch': '0xFFFFFFFF&0x00000000'}])
        self.assertNotEqual(signing.entitlements(signing.BUNDLES[1][1], self.config), original)

    def test_signing_probe_preserves_original_and_cleans_up_after_verification_failure(self):
        with tempfile.TemporaryDirectory() as folder:
            executable = Path(folder) / 'original'
            executable.write_bytes(b'original executable fixture')
            probes = []

            def sign(command, **kwargs):
                probe = Path(command[-1])
                probes.append(probe)
                self.assertNotEqual(probe, executable)
                self.assertEqual(probe.read_bytes(), executable.read_bytes())
                self.assertIn('--timestamp', command)
                self.assertNotIn('--timestamp=none', command)
                self.assertEqual(command[command.index('--options') + 1], 'runtime')
                self.assertEqual(command[command.index('--sign') + 1], self.config['signing_identity'])
                entitlements = Path(command[command.index('--entitlements') + 1])
                self.assertEqual(plistlib.loads(entitlements.read_bytes()), {})

            with mock.patch.object(signing, 'require_identity'), \
                 mock.patch.object(signing.subprocess, 'run', side_effect=sign), \
                 mock.patch.object(signing, 'verify_signature', side_effect=ValueError('bad signature')):
                with self.assertRaisesRegex(ValueError, 'bad signature'):
                    signing.test_signature(self.config, executable)
            self.assertEqual(executable.read_bytes(), b'original executable fixture')
            self.assertEqual(len(probes), 1)
            self.assertFalse(probes[0].parent.exists())

    def test_signing_probe_requires_an_authorized_identity_before_signing(self):
        with mock.patch.object(signing, 'require_identity', side_effect=ValueError('missing identity')), \
             mock.patch.object(signing.subprocess, 'run') as run:
            with self.assertRaisesRegex(ValueError, 'missing identity'):
                signing.test_signature(self.config)
            run.assert_not_called()


if __name__ == '__main__': unittest.main()
