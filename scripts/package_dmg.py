#!/usr/bin/env python3
"""Package the standalone mixer and minimal driver installer in one verified DMG."""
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
from driver_compatibility import validate_driver
from stage_vrm_assets import verify_bundle
from package_control_panel import validate_app as validate_panel
import distribution_signing

ROOT = Path(__file__).resolve().parents[1]
INSTALLER = 'Safwire Driver Installer.app'
PANEL = 'Safwire Control Panel.app'
DRIVER = 'be.kdbo.saffire.driver'
DRIVER_REL = Path('Contents/Library/SystemExtensions') / (DRIVER + '.dext')


def run(*args):
    return subprocess.run([str(a) for a in args], check=True)


def info(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())


def architectures(binary, required):
    actual = set(subprocess.check_output(['lipo', '-archs', str(binary)], text=True).split())
    if not set(required) <= actual:
        raise ValueError(f'Missing architectures in {binary.name}: {sorted(set(required) - actual)}')


def validate_bundles(installer, panel, build, release=None):
    validate_panel(panel, build)
    host = info(installer)
    if host.get('CFBundleIdentifier') != 'be.kdbo.saffire':
        raise ValueError('Wrong driver installer identity')
    if host.get('CFBundleExecutable') != 'Safwire Driver Installer':
        raise ValueError('Expected the minimal installer, not ASFW.app')
    if str(host.get('CFBundleVersion')) != str(build):
        raise ValueError('Installer build number differs from --build')
    architectures(installer / 'Contents/MacOS' / host['CFBundleExecutable'], ['x86_64', 'arm64'])
    extensions = list((installer / 'Contents/Library/SystemExtensions').glob('*.dext'))
    driver = installer / DRIVER_REL
    if extensions != [driver]:
        raise ValueError('Expected exactly the Safwire driver inside the installer')
    di = plistlib.loads((driver / 'Info.plist').read_bytes())
    if di.get('CFBundleIdentifier') != DRIVER or str(di.get('CFBundleVersion')) != str(build):
        raise ValueError('Embedded driver identity or build number differs')
    validate_driver(driver / DRIVER)
    if release:
        for data in (host, info(panel), di):
            if data.get('CFBundleShortVersionString') != release['marketing_version']:
                raise ValueError('Compiled marketing version differs from config/release.json')
    return driver


def validate_profiles(paths, config, developer_id=False):
    if developer_id:
        distribution_signing.validate(paths, config)
        distribution_signing.require_identity(config)
        return
    profiles = []
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    for kind, path, bundle, ent in [
        ('installer', paths[0], 'be.kdbo.saffire', 'SaffireDriverInstaller/Installer.entitlements'),
        ('driver', paths[1], DRIVER, 'ASFWDriver/ASFWDriver.entitlements'),
        ('panel', paths[2], 'be.kdbo.saffire.controlpanel', 'SaffireControlPanel/ControlPanel.entitlements'),
    ]:
        profile = decode(path)
        wanted = plistlib.loads((ROOT / 'driver-source' / ent).read_bytes())
        errors = audit(profile, wanted, bundle, config, now)
        if errors:
            raise ValueError(kind + ' profile: ' + '; '.join(errors))
        profiles.append(profile)
    if not set.intersection(*(set(p.get('ProvisionedDevices', [])) for p in profiles)):
        raise ValueError('The three profiles share no registered test Mac')


def source_files():
    # The driver source is generated, not a second tracked core. Include its
    # verified prepared manifest and the clean product's tracked composition.
    from prepare import prepare, ROOT as product_root
    prepare(product_root/'driver-source',check=True)
    recorded=json.loads((ROOT/'driver-source/PREPARED_FROM.json').read_text())
    source={'driver-source/'+p for p in recorded['prepared_manifest']}
    tracked=subprocess.check_output(['git','-C',str(ROOT),'ls-files','-z'],text=True)
    source.update(p for p in tracked.split('\0') if p and (ROOT/p).is_file()
                  and not p.startswith('vendor/'))
    return sorted(source)


def fingerprint(directory):
    return {str(p.relative_to(directory)): ('symlink:' + str(p.readlink()) if p.is_symlink()
            else hashlib.sha256(p.read_bytes()).hexdigest()) for p in directory.rglob('*')
            if p.is_symlink() or p.is_file()}


def validate_image_payload(stage):
    expected = {INSTALLER, PANEL, 'Applications', 'READ-ME.txt', 'SOURCE-SHA256.json'}
    actual = {entry.name for entry in stage.iterdir()}
    if actual != expected:
        raise ValueError('Unexpected or missing DMG payload; source archives are not distributed: '
                         + ', '.join(sorted(actual ^ expected)))


def create_image(stage, target, build, release, signing_identity=None):
    validate_image_payload(stage)
    run('hdiutil', 'create', '-srcfolder', stage, '-volname', f'Safwire {release["version"]}',
        '-fs', 'HFS+', '-format', 'UDZO', target)
    run('hdiutil', 'verify', target)
    if signing_identity:
        run('codesign', '--force', '--sign', signing_identity, '--timestamp', target)
        run('codesign', '--verify', '--strict', target)
    with tempfile.TemporaryDirectory(prefix='saffire-dmg-verify-') as temp:
        mount = Path(temp) / 'mounted'; mount.mkdir()
        run('hdiutil', 'attach', '-nobrowse', '-readonly', '-mountpoint', mount, target)
        try:
            validate_bundles(mount / INSTALLER, mount / PANEL, build, release)
            for name in (INSTALLER, PANEL):
                if fingerprint(stage / name) != fingerprint(mount / name):
                    raise ValueError('DMG contents differ from signed staging app: ' + name)
                run('codesign', '--verify', '--deep', '--strict', mount / name)
            if not (mount / 'Applications').is_symlink() or (mount / 'Applications').readlink() != Path('/Applications'):
                raise ValueError('Applications shortcut missing')
            if (mount / 'ASFW.app').exists():
                raise ValueError('Diagnostics app must not be in the combined image')
        finally:
            run('hdiutil', 'detach', mount)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--installer', required=True, type=Path)
    parser.add_argument('--panel', required=True, type=Path)
    parser.add_argument('--build', required=True, type=int)
    parser.add_argument('--app-profile', type=Path)
    parser.add_argument('--driver-profile', type=Path)
    parser.add_argument('--panel-profile', type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--ui-preview', action='store_true', help='UI review without DriverKit access; installer buttons disabled')
    modes.add_argument('--developer-id', action='store_true', help='Developer ID distribution signing; notarize the resulting DMG separately')
    args = parser.parse_args()
    if args.build < 1:
        parser.error('--build must be positive')
    try:
        release = release_info()
        if args.build != release["build"]:
            raise ValueError("--build must match the pinned build in config/release.json")
    except ValueError as error:
        parser.error(str(error))
    paths = [args.app_profile, args.driver_profile, args.panel_profile]
    if args.ui_preview and any(paths):
        parser.error('--ui-preview cannot be combined with signing profiles')
    if not args.ui_preview and not all(paths):
        parser.error('Signed DMG requires --app-profile, --driver-profile and --panel-profile')
    validate_bundles(args.installer, args.panel, args.build, release)
    vrm_assets = verify_bundle(args.panel)
    config = json.loads((ROOT / ('config/distribution.json' if args.developer_id else 'config/development.json')).read_text())
    if not args.ui_preview:
        validate_profiles(paths, config, args.developer_id)
    suffix = 'UI-preview' if args.ui_preview else ('developer-id' if args.developer_id else 'development')
    destination = ROOT / 'artifacts' / release['artifact_name']
    if destination.exists():
        parser.error('Output already exists; select a new beta version in config/release.json')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='saffire-dmg-') as temp:
        stage = Path(temp) / 'image'; stage.mkdir()
        installer, panel = stage / INSTALLER, stage / PANEL
        for origin, target in [(args.installer, installer), (args.panel, panel)]:
            run('ditto', '--norsrc', '--noextattr', origin, target)
            legal = target / 'Contents/Resources/OpenSource'; legal.mkdir(parents=True, exist_ok=True)
            for name in ('LICENSE', 'NOTICE'):
                shutil.copyfile(ROOT / name, legal / name)
            # Set the preview marker before sealing either app. In this mode
            # installation is disabled, and restricted entitlements are omitted.
            data = info(target); data['SaffireUIPreview'] = args.ui_preview
            data['SaffireReleaseVersion'] = release['version']
            (target / 'Contents/Info.plist').write_bytes(plistlib.dumps(data))
        driver = installer / DRIVER_REL
        driver_info = plistlib.loads((driver / 'Info.plist').read_bytes())
        if args.developer_id:
            distribution_signing.validate_hardware(driver_info, config)
        driver_info['SaffireReleaseVersion'] = release['version']
        (driver / 'Info.plist').write_bytes(plistlib.dumps(driver_info))
        objects = [(driver, args.driver_profile, 'ASFWDriver/ASFWDriver.entitlements'),
                   (installer, args.app_profile, 'SaffireDriverInstaller/Installer.entitlements'),
                   (panel, args.panel_profile, 'SaffireControlPanel/ControlPanel.entitlements')]
        for bundle, profile, ent in objects:
            embedded = bundle / ('embedded.provisionprofile' if bundle == driver else 'Contents/embedded.provisionprofile')
            if args.ui_preview:
                embedded.unlink(missing_ok=True)
                run('codesign', '--force', '--sign', '-', '--timestamp=none', bundle)
            else:
                shutil.copyfile(profile, embedded)
                if args.developer_id:
                    desired = distribution_signing.entitlements(ent, config)
                    entitlement_path = Path(temp) / (bundle.name + '.entitlements')
                    entitlement_path.write_bytes(plistlib.dumps(desired))
                    run('codesign', '--force', '--sign', config['signing_identity'], '--timestamp',
                        '--generate-entitlement-der', '--options', 'runtime', '--entitlements', entitlement_path, bundle)
                    distribution_signing.verify_signature(bundle, config, desired)
                else:
                    flags = [] if bundle == driver else ['--options', 'runtime']
                    run('codesign', '--force', '--sign', config['signing_identity'], '--timestamp=none',
                        '--generate-entitlement-der', *flags, '--entitlements', ROOT / 'driver-source' / ent, bundle)
        for bundle in (installer, panel):
            run('codesign', '--verify', '--deep', '--strict', bundle)
        files = source_files()
        manifest = {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in files}
        metadata = dict(driver_version=release['driver_version'], release_version=release['version'], release_channel=release['channel'], build=args.build, mode=suffix, source_repository=config['source_repository'], source_commit=subprocess.check_output(
            ['git', '-C', str(ROOT), 'rev-parse', 'HEAD'], text=True).strip(),
            source_dirty=bool(subprocess.check_output(['git', '-C', str(ROOT), 'status', '--porcelain'], text=True).strip()),
            source_sha256=manifest, vrm_assets=vrm_assets, upstream_lock=json.loads((ROOT/'config/upstream.lock.json').read_text()))
        (stage / 'SOURCE-SHA256.json').write_text(json.dumps(metadata, indent=2) + '\n')
        (stage / 'Applications').symlink_to('/Applications', target_is_directory=True)
        preview = ('UI PREVIEW ONLY: the driver cannot be installed and mixer hardware access is not authorized.\n\n'
                   if args.ui_preview else ('Developer ID-signed distribution build.\n\n' if args.developer_id
                   else 'Development-signed test build. Not a notarized public release.\n\n'))
        (stage / 'READ-ME.txt').write_text(f'Safwire {release["version"]} (build {args.build})\n\n' + preview +
            'INSTALLATION\n\n'
            '1. Quit Saffire MixControl and any older Saffire apps. Drag BOTH apps to Applications.\n'
            '   If upgrading from a beta with the old app names, remove the previous installer and Control Panel copies from Applications.\n'
            '2. Open Safwire Driver Installer from Applications and click Install / Update Driver.\n'
            '3. Allow the driver in System Settings > General > Login Items & Extensions > Driver Extensions,\n'
            '   and restart if the installer asks for it.\n'
            '4. Connect and switch on your Saffire, then open Safwire Control Panel.\n\n'
            'Keep Safwire Driver Installer in Applications: use it to update or remove the driver later.\n'
            'No driver is installed until you click Install / Update Driver.\n\n'
            'MACOS 15 SEQUOIA AND EARLIER\n\n'
            'These macOS versions still contain Apple\'s own FireWire driver. If the Thunderbolt to FireWire\n'
            'adapter is connected while the Mac starts up, Apple\'s driver claims the adapter first and the\n'
            'Safwire driver cannot reach your interface. Safwire Control Panel then keeps showing\n'
            '"Waiting for the Safwire driver", and System Information lists your Saffire under FireWire.\n\n'
            'After every startup: unplug the adapter\'s Thunderbolt cable from the Mac, wait a few seconds\n'
            'and plug it back in. The Safwire driver then takes over the adapter until the next restart.\n'
            'Connecting the adapter after the Mac has started works straight away.\n\n'
            'macOS 26 Tahoe and later no longer contain Apple\'s FireWire driver, so this step is not needed there.\n')
        temporary_image = Path(temp) / destination.name
        create_image(stage, temporary_image, args.build, release,
                     config['signing_identity'] if args.developer_id else None)
        shutil.move(str(temporary_image), destination)
    print(destination)


if __name__ == '__main__':
    main()
