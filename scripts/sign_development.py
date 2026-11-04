#!/usr/bin/env python3
"""Sign an already built, licensed app using authorized profiles. Never installs."""
import argparse
import json
import plistlib
import shutil
import subprocess
from pathlib import Path
from check_profiles import ROOT
from driver_compatibility import validate_driver

def verify_architectures(binary, required):
    # lipo -verify_arch rejects multiple architectures with some local toolchains.
    actual = set(subprocess.check_output(['lipo', '-archs', str(binary)], text=True).split())
    missing = set(required) - actual
    if missing:
        raise SystemExit(f'Missing architectures in {binary}: {", ".join(sorted(missing))}')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--app-profile', required=True, type=Path)
    p.add_argument('--driver-profile', required=True, type=Path)
    p.add_argument('--source', type=Path, default=ROOT/'build/development-source')
    p.add_argument('--preserve-driver-signature', action='store_true',
                   help='Keep an already signed embedded driver byte-for-byte unchanged.')
    p.add_argument('app', type=Path)
    a = p.parse_args()
    config = json.loads((ROOT/'config/development.json').read_text())
    subprocess.run(['python3',str(ROOT/'scripts/check_profiles.py'), '--app',str(a.app_profile), '--driver',str(a.driver_profile), '--source', str(a.source.resolve())],check=True)
    app = a.app.resolve()
    extensions = list((app/'Contents/Library/SystemExtensions').glob('*.dext'))
    if len(extensions) != 1:
        raise SystemExit('Expected exactly one embedded driver extension')
    driver = extensions[0]
    for path, expected in [(app/'Contents/Info.plist',config['app_id']), (driver/'Info.plist',config['driver_id'])]:
        if plistlib.loads(path.read_bytes()).get('CFBundleIdentifier') != expected:
            raise SystemExit('Unexpected bundle identifier: '+str(path))
    legal = app/'Contents/Resources/OpenSource'
    for name in ['LICENSE','NOTICE','THIRD_PARTY_NOTICES.md','Package.resolved','Licenses']:
        if not (legal/name).exists():
            raise SystemExit('Missing license resource: '+name)
    verify_architectures(app/'Contents/MacOS/ASFW', ('x86_64', 'arm64'))
    validate_driver(driver/config['driver_id'])
    tree = a.source.resolve()
    shutil.copy2(a.app_profile,app/'Contents/embedded.provisionprofile')
    if a.preserve_driver_signature:
        subprocess.run(['codesign','--verify','--strict',str(driver)],check=True)
    else:
        shutil.copy2(a.driver_profile,driver/'embedded.provisionprofile')
    # Xcode's unoptimized Swift build embeds its implementation and preview
    # libraries. Sign these nested code objects before sealing the app bundle.
    for library in sorted((app/'Contents/MacOS').glob('*.dylib')):
        subprocess.run(['codesign','--force','--sign',config['signing_identity'],
                        '--timestamp=none',str(library)],check=True)
    for bundle, ent in [(driver,tree/'ASFWDriver/ASFWDriver.entitlements'),(app,tree/'ASFW/App.entitlements')]:
        if bundle == driver and a.preserve_driver_signature:
            continue
        subprocess.run(['codesign','--force','--sign',config['signing_identity'], '--timestamp=none', '--generate-entitlement-der','--entitlements',str(ent),str(bundle)],check=True)
    subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
    print('Signed development bundle. Not notarized; new functionality requires hardware testing.')
if __name__ == '__main__':
    main()
