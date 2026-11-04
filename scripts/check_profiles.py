#!/usr/bin/env python3
"""Fail closed on missing development-profile grants. Does not sign or install."""
import argparse
import datetime
import fnmatch
import hashlib
import json
import plistlib
import subprocess
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]

def pci_covers(granted, requested):
    # Support Apple's primary-match masks; unsupported matching forms fail closed.
    if not isinstance(granted, list) or not isinstance(requested, list):
        return False
    for request in requested:
        if set(request) != {'IOPCIPrimaryMatch'}:
            return False
        try:
            device = int(request['IOPCIPrimaryMatch'], 16)
            covered = False
            for entry in granted:
                if set(entry) != {'IOPCIPrimaryMatch'}:
                    continue
                for term in entry['IOPCIPrimaryMatch'].split():
                    parts = term.split('&')
                    if len(parts) > 2:
                        continue
                    value = int(parts[0], 16)
                    mask = int(parts[1], 16) if len(parts) == 2 else 0xffffffff
                    covered |= device & mask == value & mask
            if not covered:
                return False
        except (ValueError, TypeError, AttributeError):
            return False
    return True

def permitted(key, wanted, granted):
    if key == 'com.apple.developer.driverkit.transport.pci':
        # Provisioning authorization is not PCI hardware matching. The M4
        # rejected an exact device string under a mask-valued profile grant.
        # Require identical structured values conservatively before signing.
        return isinstance(wanted, list) and bool(wanted) and wanted == granted
    if isinstance(wanted, bool):
        return granted is wanted
    if isinstance(wanted, str):
        return isinstance(granted, str) and fnmatch.fnmatchcase(wanted, granted)
    if isinstance(wanted, list):
        return isinstance(granted, list) and all(any(permitted(key, w, g) for g in granted) for w in wanted)
    return wanted == granted

def audit(profile, desired, bundle, config, now, distribution=False):
    errors = []
    ent = profile.get('Entitlements', {})
    if profile.get('ExpirationDate', datetime.datetime.min) <= now:
        errors.append('Profile expired or expiration missing')
    if config['team_id'] not in profile.get('TeamIdentifier', []):
        errors.append('Wrong developer team')
    if ent.get('com.apple.application-identifier') != config['team_id'] + '.' + bundle:
        errors.append('Wrong application identifier')
    certificates = {hashlib.sha1(c).hexdigest().upper() for c in profile.get('DeveloperCertificates', [])}
    if config['signing_identity'].upper() not in certificates:
        errors.append('Signing certificate not covered by profile')
    if distribution:
        if profile.get('ProvisionsAllDevices') is not True or profile.get('ProvisionedDevices'):
            errors.append('Developer ID distribution profile required')
        if 'OSX' not in profile.get('Platform', []):
            errors.append('macOS distribution profile required')
        if ent.get('get-task-allow') or ent.get('com.apple.security.get-task-allow'):
            errors.append('Debugging entitlement forbidden in distribution profile')
    elif not profile.get('ProvisionedDevices'):
        errors.append('No registered development devices')
    for key, value in desired.items():
        if key == 'com.apple.security.app-sandbox' and value is False:
            continue
        if key not in ent or not permitted(key, value, ent[key]):
            errors.append('Missing or insufficient grant: ' + key)
    return errors

def decode(path):
    result = subprocess.run(['security', 'cms', '-D', '-i', str(path)], check=True, capture_output=True)
    return plistlib.loads(result.stdout)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--driver', required=True, type=Path)
    parser.add_argument('--source', type=Path, default=ROOT/'build/development-source')
    args = parser.parse_args()
    config = json.loads((ROOT/'config/development.json').read_text())
    tree = args.source.resolve()
    profiles = {}
    failures = []
    for kind, relative in [('app', 'ASFW/App.entitlements'), ('driver', 'ASFWDriver/ASFWDriver.entitlements')]:
        profiles[kind] = decode(getattr(args, kind))
        wanted = plistlib.loads((tree/relative).read_bytes())
        errors = audit(profiles[kind], wanted, config[kind+'_id'], config, datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None))
        print(kind + ': ' + ('PASS' if not errors else '\n  ' + '\n  '.join(errors)))
        failures.extend(errors)
    if not set(profiles['app'].get('ProvisionedDevices', [])) & set(profiles['driver'].get('ProvisionedDevices', [])):
        failures.append('App and driver profiles share no test device')
        print(failures[-1])
    print('Profile authorization check only; macOS signature validation and M4 activation remain required.')
    raise SystemExit(1 if failures else 0)
if __name__ == '__main__':
    main()
