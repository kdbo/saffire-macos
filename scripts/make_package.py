#!/usr/bin/env python3
"""Build and sign the current prepared source, then verify a distributable test ZIP."""
import argparse
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import tarfile
from pathlib import Path
from release_version import release_info
from stage_vrm_assets import FILES as VRM_FILES, PROVENANCE as VRM_PROVENANCE, verify_bundle

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'build/development-source'


def run(args, *, env=None, log=None):
    print('+ ' + ' '.join(map(str, args)), flush=True)
    if log:
        print(f'  Build output: {log}', flush=True)
        with log.open('w') as output:
            subprocess.run(list(map(str, args)), cwd=ROOT, env=env,
                           stdout=output, stderr=subprocess.STDOUT, check=True)
    else:
        subprocess.run(list(map(str, args)), cwd=ROOT, env=env, check=True)


def main():
    global SOURCE
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', required=True, type=int, help='New, unused positive build number')
    parser.add_argument('--source', type=Path, default=SOURCE, help='Prepared source tree to build and sign')
    parser.add_argument('--check', action='store_true', help='Check prerequisites only; no build or signing')
    parser.add_argument('--app-profile', type=Path, default=Path.home() / 'Downloads/Saffire_AppProfiel.provisionprofile')
    parser.add_argument('--driver-profile', type=Path, default=Path.home() / 'Downloads/Driverkit_Developmentprofiel.provisionprofile')
    parser.add_argument('--notes', type=Path, help='Optional English release notes to include')
    parser.add_argument('--license-archive', type=Path, default=ROOT / 'artifacts/Saffire-input-20/ASFW.app/Contents/Resources/OpenSource')
    args = parser.parse_args()
    SOURCE = args.source.resolve()
    if args.build < 1:
        parser.error('--build must be positive')
    try:
        release = release_info()
    except ValueError as error:
        parser.error(str(error))
    if args.build != release['build']:
        parser.error('--build must match the pinned build in config/release.json')
    destination = ROOT / f'artifacts/Saffire-development-{args.build}'
    archive = destination.with_suffix('.zip')
    if destination.exists() or archive.exists():
        parser.error(f'Output already exists: {destination}. Choose an unused build number.')
    env = dict(os.environ)
    env['ASFW_VERSION_OVERRIDE'] = release['driver_version']
    env.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    for tool in ('xcodebuild', 'codesign', 'ditto', 'lipo', 'security'):
        if not shutil.which(tool):
            parser.error(f'Missing tool: {tool}')
    if SOURCE == (ROOT / 'build/development-source').resolve():
        # The prepared tree is a copy of driver-source. A stale one still signs
        # cleanly and stamps the new build number, so a package built from it
        # looks correct in every way while containing superseded code. Nothing
        # downstream can detect that, so refuse here - before any other
        # prerequisite, since every one of those is satisfiable by a stale tree.
        # A tree passed explicitly via --source (a reconstruction, a bisect) is
        # exempt: differing from the tracked source is the point of those.
        staleness = subprocess.run(
            [sys.executable, ROOT / 'scripts/prepare_source.py', '--check'],
            cwd=ROOT, capture_output=True, text=True)
        if staleness.returncode != 0:
            parser.error((staleness.stderr or staleness.stdout).strip())
        print(staleness.stdout.strip(), flush=True)
    project = SOURCE / 'ASFW.xcodeproj'
    resolved = project / 'project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
    for path in (project, resolved, args.app_profile, args.driver_profile,
                 Path(env['DEVELOPER_DIR'])):
        if not path.exists():
            parser.error(f'Missing prerequisite: {path}')
    for name in ('LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'Package.resolved', 'Licenses'):
        if not (args.license_archive / name).exists():
            parser.error(f'Missing license resource: {args.license_archive / name}')
    def check_dependencies():
        if json.loads(resolved.read_text()) != json.loads((args.license_archive / 'Package.resolved').read_text()):
            raise RuntimeError('Dependencies changed. Update the license archive before packaging.')
    check_dependencies()
    if args.notes and not args.notes.is_file():
        parser.error(f'Notes not found: {args.notes}')
    run([sys.executable, ROOT / 'scripts/check_profiles.py', '--app', args.app_profile,
         '--driver', args.driver_profile, '--source', SOURCE])
    if args.check:
        print('Prerequisites passed. Certificate/private-key access is checked when signing.')
        return
    derived = ROOT / f'build/PackageDerivedData-{args.build}'
    log = ROOT / f'build/package-{args.build}.log'
    run(['xcodebuild', '-project', project, '-scheme', 'ASFW', '-configuration', 'Release',
         '-derivedDataPath', derived, '-clonedSourcePackagesDirPath', ROOT / 'build/SequoiaDerivedData/SourcePackages',
         '-disableAutomaticPackageResolution', 'ONLY_ACTIVE_ARCH=NO', 'CODE_SIGNING_ALLOWED=NO',
         'CODE_SIGNING_REQUIRED=NO', f'CURRENT_PROJECT_VERSION={args.build}',
         f'MARKETING_VERSION={release["marketing_version"]}', 'build'], env=env, log=log)
    check_dependencies()
    compiled = derived / 'Build/Products/Release/ASFW.app'
    vrm_assets = verify_bundle(compiled)
    driver = json.loads((ROOT / 'config/development.json').read_text())['driver_id']
    for rel in ('Contents/Info.plist', f'Contents/Library/SystemExtensions/{driver}.dext/Info.plist'):
        if str(plistlib.loads((compiled / rel).read_bytes())['CFBundleVersion']) != str(args.build):
            raise RuntimeError(f'Wrong compiled build number: {rel}')
        if plistlib.loads((compiled / rel).read_bytes())['CFBundleShortVersionString'] != release['marketing_version']:
            raise RuntimeError(f'Wrong compiled marketing version: {rel}')
    # Stage in a temporary directory: a failed run leaves no published package.
    with tempfile.TemporaryDirectory(prefix='saffire-package-') as tmp:
        package = Path(tmp) / destination.name
        app = package / 'ASFW.app'
        run(['ditto', '--norsrc', '--noextattr', '--noqtn', compiled, app])
        app_info = app / 'Contents/Info.plist'
        metadata = plistlib.loads(app_info.read_bytes())
        metadata['SaffireReleaseVersion'] = release['version']
        app_info.write_bytes(plistlib.dumps(metadata))
        legal = app / 'Contents/Resources/OpenSource'
        shutil.copytree(args.license_archive, legal, dirs_exist_ok=True)
        shutil.copytree(ROOT / 'docs', legal / 'ProjectDocs', dirs_exist_ok=True)
        manifest = {}
        for path in SOURCE.rglob('*'):
            if path.is_file() and path.suffix in ('.cpp', '.hpp', '.h', '.iig', '.swift', '.yml', '.entitlements') and not any(part in ('references', '.git', 'build', 'SourcePackages') for part in path.relative_to(SOURCE).parts):
                manifest[str(path.relative_to(SOURCE))] = hashlib.sha256(path.read_bytes()).hexdigest()
        (legal / 'VRM-ASSETS.json').write_text(json.dumps(vrm_assets,indent=2)+'\n')
        (legal / 'SOURCE-SHA256.json').write_text(json.dumps(manifest, indent=2) + '\n')
        if (SOURCE / 'RECONSTRUCTION.json').is_file():
            shutil.copy2(SOURCE / 'RECONSTRUCTION.json', legal / 'RECONSTRUCTION.json')
        # Preserve the actual source, not only hashes and historical patches.
        with tarfile.open(package / 'Source.tar.gz', 'w:gz') as snapshot:
            for path in sorted(SOURCE.rglob('*')):
                relative = path.relative_to(SOURCE)
                private_vrm=relative.parts[:2]==('Resources','VRM') and relative.name in (*VRM_FILES,VRM_PROVENANCE)
                if not private_vrm and path.is_file() and not path.is_symlink() and not any(
                    part in ('references', '.git', 'build', 'ASFW.xcodeproj', 'SourcePackages', '__pycache__')
                    for part in relative.parts
                ):
                    snapshot.add(path, arcname=str(Path('source') / relative), recursive=False)
        with (legal / 'THIRD_PARTY_NOTICES.md').open('a') as output:
            output.write(f'\nDevelopment build {args.build}: existing licenses and notices preserved. '
                         'The locked integration fork retains driver modification history; ProjectDocs contains maintained product documentation. '
                         'SOURCE-SHA256.json identifies the prepared source used for this build.\n')
        notes = (ROOT / 'docs/SELF-BUILD.md').read_text()
        if args.notes:
            notes += '\n\n' + args.notes.read_text()
        (package / 'READ-ME.md').write_text(f'# Saffire {release["version"]} (development build {args.build})\n\n' + notes)
        shutil.copy2(ROOT / 'scripts/install_development.sh', package / 'install.sh')
        run([sys.executable, ROOT / 'scripts/sign_development.py', '--app-profile', args.app_profile,
             '--driver-profile', args.driver_profile, '--source', SOURCE, app])
        zipped = Path(tmp) / archive.name
        run(['ditto', '-c', '-k', '--norsrc', '--noextattr', '--noqtn', '--keepParent', package, zipped])
        unpacked = Path(tmp) / 'verify'
        run(['ditto', '-x', '-k', zipped, unpacked])
        run(['codesign', '--verify', '--deep', '--strict', unpacked / package.name / 'ASFW.app'])
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(package, destination)
        shutil.copy2(zipped, archive)
    print(f'\nREADY: {archive}\nBuild log: {log}\nNot installed. Hardware behavior is not validated by packaging.')


if __name__ == '__main__':
    try:
        main()
    except (subprocess.CalledProcessError, RuntimeError, OSError) as error:
        print(f'FAILED: {error}', file=sys.stderr)
        sys.exit(1)
