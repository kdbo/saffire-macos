#!/usr/bin/env python3
"""Validate Developer ID authorization; optionally test signing without building."""
import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from check_profiles import audit, decode, pci_covers

ROOT = Path(__file__).resolve().parents[1]
BUNDLES = [
    ('be.kdbo.saffire', 'SaffireDriverInstaller/Installer.entitlements'),
    ('be.kdbo.saffire.driver', 'ASFWDriver/ASFWDriver.entitlements'),
    ('be.kdbo.saffire.controlpanel', 'SaffireControlPanel/ControlPanel.entitlements'),
]


def entitlements(relative, config):
    desired = plistlib.loads((ROOT / 'driver-source' / relative).read_bytes())
    if relative == BUNDLES[1][1]:
        # Distribution authorization must exactly match the approved profile.
        # Hardware matching stays restricted by the driver's Info.plist.
        desired['com.apple.developer.driverkit.transport.pci'] = config['driver_pci']
    return desired


def validate(paths, config):
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    if config.get('driver_pci') != [{'IOPCIPrimaryMatch': '0x000011c1&0x0000FFFF'}]:
        raise ValueError('Distribution PCI configuration needs an explicit reviewed controller grant')
    for path, (bundle, relative) in zip(paths, BUNDLES, strict=True):
        errors = audit(decode(path), entitlements(relative, config), bundle, config, now,
                       distribution=True)
        if errors:
            raise ValueError(bundle + ': ' + '; '.join(errors))


def require_identity(config):
    listing = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
    if not any(config['signing_identity'] in line and 'Developer ID Application:' in line
               for line in listing.splitlines()):
        raise ValueError('The approved Developer ID Application certificate/private key is not available')


def validate_hardware(driver_info, config):
    matches = [p['IOPCIMatch'] for p in driver_info.get('IOKitPersonalities', {}).values()
               if 'IOPCIMatch' in p]
    if not matches or not all(pci_covers(config['driver_pci'], [{'IOPCIPrimaryMatch': match}])
                              for match in matches):
        raise ValueError('Driver hardware matching exceeds its approved distribution PCI grant')


def verify_signature(bundle, config, desired=None):
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(bundle)], check=True)
    detail = subprocess.run(['codesign', '-dv', '--verbose=4', str(bundle)],
                            check=True, capture_output=True, text=True).stderr
    if not all(value in detail for value in ('Authority=Developer ID Application:',
               'TeamIdentifier=' + config['team_id'], 'Timestamp=', 'runtime')):
        raise ValueError('Developer ID signature requires the correct team, secure timestamp and hardened runtime')
    if desired is not None:
        result = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(bundle)],
                                check=True, capture_output=True)
        if plistlib.loads(result.stdout) != desired:
            raise ValueError('Signed entitlements differ from the audited distribution entitlements')


def test_signature(config, executable=Path('/usr/bin/true')):
    # Sign a private disposable copy, never the system executable or a product.
    # This exercises CI private-key access and Apple's timestamp service without
    # compiling, creating a distribution package or submitting software to Apple.
    require_identity(config)
    with tempfile.TemporaryDirectory(prefix='saffire-signing-check-',
                                     dir=os.environ.get('RUNNER_TEMP')) as temporary:
        probe = Path(temporary) / 'signing-check'
        shutil.copyfile(executable, probe)
        probe.chmod(0o755)
        empty_entitlements = Path(temporary) / 'empty-entitlements.plist'
        empty_entitlements.write_bytes(plistlib.dumps({}))
        subprocess.run(['codesign', '--force', '--sign', config['signing_identity'],
                        '--identifier', 'be.kdbo.saffire.signing-check', '--timestamp',
                        '--options', 'runtime', '--entitlements', str(empty_entitlements),
                        str(probe)], check=True)
        verify_signature(probe, config)
    print('Developer ID private key, secure timestamp and hardened runtime verified; temporary probe removed.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app-profile', required=True, type=Path)
    parser.add_argument('--driver-profile', required=True, type=Path)
    parser.add_argument('--panel-profile', required=True, type=Path)
    parser.add_argument('--require-identity', action='store_true')
    parser.add_argument('--test-signing', action='store_true',
                        help='Sign and verify a temporary existing executable; no compile, package or submission')
    args = parser.parse_args()
    config = json.loads((ROOT / 'config/distribution.json').read_text())
    validate([args.app_profile, args.driver_profile, args.panel_profile], config)
    if args.require_identity:
        require_identity(config)
    validate_hardware(plistlib.loads((ROOT / 'driver-source/ASFWDriver/Info.plist').read_bytes()), config)
    if args.test_signing:
        test_signature(config)
    print('Developer ID profiles: all three identities, certificate and required grants verified; Agere PCI only.')


if __name__ == '__main__':
    main()
