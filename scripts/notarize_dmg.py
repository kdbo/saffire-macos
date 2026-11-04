#!/usr/bin/env python3
"""Submit a signed DMG, preserve its submission ID, and verify Apple's ticket."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

from release_version import release_info

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save(path, record):
    temporary = path.with_name(path.name + '.tmp')
    temporary.write_text(json.dumps(record, indent=2) + '\n')
    temporary.replace(path)


def credentials(directory):
    key_id = os.environ.get('APPLE_API_KEY_ID', '').strip()
    issuer = os.environ.get('APPLE_API_ISSUER_ID', '').strip()
    private_key = os.environ.get('APPLE_API_PRIVATE_KEY', '').strip()
    if not key_id.isalnum() or not issuer or not private_key:
        raise ValueError('Set APPLE_API_KEY_ID, APPLE_API_ISSUER_ID and APPLE_API_PRIVATE_KEY')
    try:
        uuid.UUID(issuer)
    except ValueError:
        raise ValueError('APPLE_API_ISSUER_ID must be the Team Key Issuer UUID') from None
    if not private_key.startswith('-----BEGIN PRIVATE KEY-----\n') or not private_key.endswith('-----END PRIVATE KEY-----'):
        raise ValueError('APPLE_API_PRIVATE_KEY must contain the complete .p8 PEM with actual newlines')
    key = directory / 'AuthKey.p8'
    key.write_text(private_key + '\n')
    key.chmod(0o600)
    return ['--key', str(key), '--key-id', key_id, '--issuer', issuer]


def notary(arguments, auth, check=True):
    return subprocess.run(['xcrun', 'notarytool', *map(str, arguments), *auth],
                          check=check, capture_output=True, text=True)


def notarize(asset, auth, resume=False, timeout='25m'):
    release = release_info()
    if not asset.is_file() or asset.name != release['artifact_name']:
        raise ValueError('Expected the combined DMG pinned by config/release.json')
    # Validate the signed container before sending anything to Apple.
    subprocess.run(['codesign', '--verify', '--strict', str(asset)], check=True)
    detail = subprocess.run(['codesign', '-dv', '--verbose=4', str(asset)],
                            check=True, capture_output=True, text=True).stderr
    config = json.loads((ROOT / 'config/distribution.json').read_text())
    if not all(item in detail for item in ('Authority=Developer ID Application:',
               'TeamIdentifier=' + config['team_id'], 'Timestamp=')):
        raise ValueError('Notarization requires the approved Developer ID-signed and timestamped DMG')
    receipt = asset.with_name(asset.name + '.notarization.json')
    commit = subprocess.check_output(['git', '-C', str(ROOT), 'rev-parse', 'HEAD'], text=True).strip()
    if resume:
        record = json.loads(receipt.read_text())
        if (record.get('input_sha256') != digest(asset) or record.get('source_commit') != commit
                or record.get('release_version') != release['version'] or record.get('build') != release['build']):
            raise ValueError('Cannot resume notarization for different bytes, source or version/build')
    else:
        if receipt.exists():
            raise ValueError('A submission receipt already exists; use --resume to avoid duplicate submissions')
        submitted = json.loads(notary(['submit', asset, '--output-format', 'json', '--no-progress'], auth).stdout)
        submission_id = str(uuid.UUID(submitted['id']))
        record = dict(submission_id=submission_id, status='Submitted', artifact=asset.name,
                      input_sha256=digest(asset), release_version=release['version'], build=release['build'],
                      source_commit=commit, stapled=False, gatekeeper_accepted=False)
        # Persist before waiting; a runner timeout must not lose the Apple ID.
        save(receipt, record)
    submission_id = str(uuid.UUID(record['submission_id']))
    print('Apple submission: ' + submission_id, flush=True)
    waited = notary(['wait', submission_id, '--timeout', timeout,
                     '--output-format', 'json', '--no-progress'], auth, check=False)
    try:
        result = json.loads(waited.stdout)
    except json.JSONDecodeError:
        result = {}
    record['status'] = result.get('status', 'Unknown')
    save(receipt, record)
    log = asset.with_name(asset.name + '.notary-log.json')
    notary(['log', submission_id, log], auth, check=False)
    if waited.returncode or record['status'] != 'Accepted':
        raise ValueError(f'Notarization is {record["status"]}; no release may be published. '
                         f'Keep the DMG and {receipt.name}; resume this submission instead of rebuilding.')
    subprocess.run(['xcrun', 'stapler', 'staple', str(asset)], check=True)
    subprocess.run(['xcrun', 'stapler', 'validate', str(asset)], check=True)
    subprocess.run(['codesign', '--verify', '--strict', str(asset)], check=True)
    subprocess.run(['spctl', '--assess', '--type', 'open', '--context',
                    'context:primary-signature', '--verbose=2', str(asset)], check=True)
    record.update(stapled=True, gatekeeper_accepted=True, sha256=digest(asset))
    save(receipt, record)
    print('Accepted, stapled and Gatekeeper-verified: ' + str(asset))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--asset', type=Path)
    parser.add_argument('--check-credentials', action='store_true', help='Read submission history to validate credentials without uploading anything')
    parser.add_argument('--resume', action='store_true', help='Wait on the ID saved beside an unchanged, previously submitted DMG')
    args = parser.parse_args()
    if args.check_credentials and (args.asset or args.resume):
        parser.error('--check-credentials cannot submit or resume an asset')
    if not args.check_credentials and not args.asset:
        parser.error('--asset is required')
    try:
        with tempfile.TemporaryDirectory(prefix='saffire-notary-', dir=os.environ.get('RUNNER_TEMP')) as temp:
            auth = credentials(Path(temp))
            if args.check_credentials:
                notary(['history', '--output-format', 'json'], auth)
                print('App Store Connect API credentials validated; no upload performed.')
            else:
                notarize(args.asset.resolve(), auth, args.resume)
    except ValueError as error:
        parser.exit(2, str(error) + '\n')


if __name__ == '__main__':
    main()
