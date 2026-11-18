#!/usr/bin/env python3
"""Package the standalone mixer with an independently authorized signing profile."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from check_profiles import audit, decode
from release_version import release_info
from stage_vrm_assets import verify_bundle
import distribution_signing

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = 'be.kdbo.saffire.controlpanel'
APP_NAME = 'Saffire Control Panel.app'


def validate_app(app, build):
    info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != BUNDLE_ID:
        raise ValueError('Expected the standalone Control Panel bundle, not ASFW.app')
    if str(info.get('CFBundleVersion')) != str(build):
        raise ValueError('Compiled bundle version differs from --build')
    if (app/'Contents/Library/SystemExtensions').exists():
        raise ValueError('The standalone package must not embed a driver')
    binary = app/'Contents/MacOS'/info['CFBundleExecutable']
    arches = set(subprocess.check_output(['lipo','-archs',str(binary)],text=True).split())
    if not {'x86_64','arm64'} <= arches:
        raise ValueError('Both Intel and Apple Silicon app slices are required')
    return info


def validate_profile(path, config, developer_id=False):
    wanted = plistlib.loads((ROOT/'driver-source/SaffireControlPanel/ControlPanel.entitlements').read_bytes())
    errors = audit(decode(path), wanted, BUNDLE_ID, config,
                   datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
                   distribution=developer_id)
    if errors:
        raise ValueError('Standalone profile does not authorize this app: ' + '; '.join(errors))
    if developer_id:
        distribution_signing.require_identity(config)
    return wanted


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',required=True,type=Path)
    parser.add_argument('--build',required=True,type=int)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--profile',type=Path,help='Signing profile for the standalone bundle ID')
    mode.add_argument('--ui-preview',action='store_true',help='Ad-hoc GUI preview without DriverKit entitlements')
    parser.add_argument('--developer-id',action='store_true',help='Use Developer ID distribution signing with --profile')
    args = parser.parse_args()
    if args.developer_id and not args.profile:
        parser.error('--developer-id requires --profile and cannot be used with --ui-preview')
    if args.build<1: parser.error('--build must be positive')
    try:
        release = release_info()
    except ValueError as error:
        parser.error(str(error))
    if args.build != release['build']:
        parser.error('--build must match the pinned build in config/release.json')
    compiled = validate_app(args.app,args.build)
    vrm_assets = verify_bundle(args.app)
    if compiled.get('CFBundleShortVersionString') != release['marketing_version']:
        parser.error('Compiled marketing version differs from config/release.json')
    config = json.loads((ROOT/('config/distribution.json' if args.developer_id else 'config/development.json')).read_text())
    entitlements = ROOT/'driver-source/SaffireControlPanel/ControlPanel.entitlements'
    if args.profile:
        try:
            wanted = validate_profile(args.profile, config, args.developer_id)
        except ValueError as error:
            parser.error(str(error))
    suffix = 'UI-preview' if args.ui_preview else ('developer-id' if args.developer_id else 'development')
    name = f'Saffire-Control-Panel-{release["version"]}-build{args.build}-{suffix}'
    destination = ROOT/'artifacts'/name
    archive = destination.parent / (destination.name + '.zip')
    if destination.exists() or archive.exists(): parser.error('Output exists; increment the pinned version/build pair')
    destination.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='saffire-control-panel-package-') as temp:
        package = Path(temp)/name;package.mkdir()
        app = package/APP_NAME
        subprocess.run(['ditto','--norsrc','--noextattr',str(args.app),str(app)],check=True)
        legal = app/'Contents/Resources/OpenSource';legal.mkdir(parents=True,exist_ok=True)
        for filename in ('LICENSE','NOTICE'): shutil.copyfile(ROOT/filename,legal/filename)
        data = plistlib.loads((app/'Contents/Info.plist').read_bytes())
        data['SaffireReleaseVersion'] = release['version']
        data['SaffireUIPreview'] = args.ui_preview
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps(data))
        if args.profile:
            shutil.copyfile(args.profile,app/'Contents/embedded.provisionprofile')
            subprocess.run(['codesign','--force','--options','runtime','--timestamp','--sign',config['signing_identity'],
                            '--generate-entitlement-der','--entitlements',str(entitlements),str(app)],check=True)
            if args.developer_id:
                distribution_signing.verify_signature(app, config, wanted)
        else:
            # Restricted DriverKit grants must never be asserted under an ad-hoc
            # signature. This artifact is expressly a GUI preview, not a signed client.
            subprocess.run(['codesign','--force','--sign','-','--timestamp=none',str(app)],check=True)
        subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
        commit = subprocess.check_output(['git','-C',str(ROOT),'rev-parse','HEAD'],text=True).strip()
        source = {}
        for path in subprocess.check_output(['git','-C',str(ROOT),'ls-files','-z','--cached','--others','--exclude-standard','--','driver-source','config','scripts'],text=True).split('\0'):
            if path and (ROOT/path).is_file(): source[path]=hashlib.sha256((ROOT/path).read_bytes()).hexdigest()
        metadata = dict(release_version=release['version'],release_channel=release['channel'],source_repository=config['source_repository'],source_commit=commit,source_dirty=bool(subprocess.check_output(['git','-C',str(ROOT),'status','--porcelain','--','driver-source','config','scripts'],text=True).strip()),
                        bundle_id=BUNDLE_ID,build=args.build,mode=suffix,driver_access_authorized=bool(args.profile),notarized=False,source_sha256=source,vrm_assets=vrm_assets)
        (package/'SOURCE-SHA256.json').write_text(json.dumps(metadata,indent=2)+'\n')
        note = ('UI PREVIEW: this ad-hoc build does not carry the restricted DriverKit user-client entitlement.\n'
                'Use it to inspect the standalone window and icon. Device control requires a signed build.\n\n') if args.ui_preview else (
                    'Developer ID-signed standalone Saffire Control Panel. This ZIP has not been submitted for notarization.\n\n'
                    if args.developer_id else 'Development-signed standalone Saffire Control Panel. Not a notarized public release.\n\n')
        (package/'READ-ME.txt').write_text(f'Saffire Control Panel {release["version"]} (build {args.build})\n\n'+note+
            'Install separately: drag Saffire Control Panel.app to Applications (or ~/Applications), then open it.\n'
            'The Saffire driver must already be installed and enabled with Saffire Driver Installer.\n'
            'Keep Saffire Driver Installer installed; this package does not replace or reinstall the driver.\n'
            'The mixer uses its own window and Dock icon.\n\n'
            'On macOS 15 Sequoia and earlier, Apple\'s own FireWire driver claims the Thunderbolt to FireWire adapter\n'
            'when it is connected while the Mac starts up. If the Control Panel keeps showing "Waiting for the Saffire\n'
            'driver", unplug the adapter\'s Thunderbolt cable from the Mac and plug it back in.\n')
        temporary_archive = Path(temp)/(name+'.zip')
        subprocess.run(['ditto','-c','-k','--keepParent',str(package),str(temporary_archive)],check=True)
        shutil.move(str(package),destination)
        shutil.move(str(temporary_archive),archive)
    print(archive)


if __name__=='__main__': main()
