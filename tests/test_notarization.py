import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import notarize_dmg as notarization


class NotarizationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.asset = self.directory / 'Saffire-0.1.0-beta3-build1032.dmg'
        self.asset.write_bytes(b'DMG fixture')
        self.receipt = self.asset.with_name(self.asset.name + '.notarization.json')
        self.sha = 'a' * 40
        self.submission = '11111111-2222-4333-8444-555555555555'
        self.status = 'Accepted'
        self.commands = []
        self.notary_calls = []
        for patch in [
            mock.patch.object(notarization, 'release_info', return_value=dict(
                version='0.1.0-beta3', build=1032, artifact_name=self.asset.name)),
            mock.patch.object(notarization.subprocess, 'check_output', return_value=self.sha),
            mock.patch.object(notarization.subprocess, 'run', side_effect=self.run_command),
            mock.patch.object(notarization, 'notary', side_effect=self.run_notary),
        ]:
            patch.start(); self.addCleanup(patch.stop)

    def run_command(self, args, **kwargs):
        self.commands.append(args)
        if args[:3] == ['xcrun', 'stapler', 'staple']:
            self.asset.write_bytes(b'DMG fixture with stapled ticket')
        detail = 'Authority=Developer ID Application: Test\nTeamIdentifier=63NB2F4S55\nTimestamp=now\n'
        return subprocess.CompletedProcess(args, 0, stdout='', stderr=detail)

    def run_notary(self, args, auth, check=True):
        self.notary_calls.append(args)
        if args[0] == 'submit': result = dict(id=self.submission)
        elif args[0] == 'wait':
            self.assertEqual(json.loads(self.receipt.read_text())['submission_id'], self.submission,
                             'The submission must survive a runner timeout before waiting finishes')
            result = dict(status=self.status)
        else: result = {}
        return subprocess.CompletedProcess(args, 0 if self.status != 'In Progress' else 75,
                                           stdout=json.dumps(result), stderr='')

    def test_success_binds_the_receipt_to_final_stapled_bytes_and_source(self):
        notarization.notarize(self.asset, [])
        record = json.loads(self.receipt.read_text())
        self.assertEqual(record['status'], 'Accepted')
        self.assertEqual(record['source_commit'], self.sha)
        self.assertEqual(record['sha256'], hashlib.sha256(self.asset.read_bytes()).hexdigest())
        self.assertNotEqual(record['input_sha256'], record['sha256'])
        self.assertTrue(record['stapled'] and record['gatekeeper_accepted'])
        self.assertTrue(any(c[:3] == ['xcrun', 'stapler', 'validate'] for c in self.commands))
        self.assertTrue(any(c[0] == 'spctl' for c in self.commands))

    def test_pending_and_rejected_submissions_cannot_pass_to_distribution(self):
        for status in ('In Progress', 'Invalid'):
            self.receipt.unlink(missing_ok=True)
            self.commands.clear()
            self.status = status
            with self.assertRaisesRegex(ValueError, 'no release may be published'):
                notarization.notarize(self.asset, [])
            record = json.loads(self.receipt.read_text())
            self.assertEqual(record['status'], status)
            self.assertFalse(record['stapled'] or record['gatekeeper_accepted'])
            self.assertFalse(any(c[0] == 'spctl' or c[:2] == ['xcrun', 'stapler'] for c in self.commands))

    def test_resume_reuses_submission_and_rejects_changed_dmg(self):
        self.status = 'In Progress'
        with self.assertRaises(ValueError): notarization.notarize(self.asset, [])
        self.status = 'Accepted'; self.notary_calls.clear()
        notarization.notarize(self.asset, [], resume=True)
        self.assertFalse(any(c[0] == 'submit' for c in self.notary_calls))
        self.asset.write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, 'different bytes'):
            notarization.notarize(self.asset, [], resume=True)

    def test_existing_receipt_does_not_silently_create_another_submission(self):
        self.receipt.write_text('{}')
        with self.assertRaisesRegex(ValueError, 'already exists'):
            notarization.notarize(self.asset, [])
        self.assertFalse(self.notary_calls)

    def test_api_private_key_is_written_only_to_a_private_temporary_file(self):
        env = dict(APPLE_API_KEY_ID='ABCDEFGHIJ', APPLE_API_ISSUER_ID=self.submission,
                   APPLE_API_PRIVATE_KEY='-----BEGIN PRIVATE KEY-----\nfixture\n-----END PRIVATE KEY-----')
        with mock.patch.dict(os.environ, env):
            args = notarization.credentials(self.directory)
            key = Path(args[1])
            self.assertEqual(key.stat().st_mode & 0o777, 0o600)
            self.assertNotIn('fixture', ' '.join(args))
        env['APPLE_API_PRIVATE_KEY'] = 'placeholder'
        with mock.patch.dict(os.environ, env), self.assertRaisesRegex(ValueError, 'complete .p8 PEM'):
            notarization.credentials(self.directory)


if __name__ == '__main__': unittest.main()
