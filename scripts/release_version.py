#!/usr/bin/env python3
"""Read the canonical beta-only release version, separate from macOS build numbers."""
import argparse
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
BETA_VERSION = re.compile(r'([0-9]+)\.([0-9]+)\.([0-9]+)-beta([0-9]+)')


def release_info(root=ROOT):
    policy = json.loads((root / 'config/release.json').read_text())
    version = policy.get('version', '')
    match = BETA_VERSION.fullmatch(version) if isinstance(version, str) else None
    if policy.get('channel') != 'beta' or not match or int(match.group(4)) < 1:
        raise ValueError('Only beta releases are allowed: X.Y.Z-betaN (for example 0.1.0-beta1; zero padding is optional). RC and stable releases are disabled.')
    build = policy.get('build')
    if type(build) is not int or not 1 <= build <= 9999:
        raise ValueError('The release must pin an integer build number between 1 and 9999')
    driver_version = f'{version}+build.{build}'
    if len(driver_version) > 31:
        raise ValueError('Release/build identifier exceeds the driver version field (31 characters)')
    return dict(version=version, build=build, driver_version=driver_version, channel='beta',
                marketing_version='.'.join(str(int(n)) for n in match.groups()[:3]),
                artifact_name=f'Safwire-{version}.dmg')


def diagnostic_info(build, root=ROOT):
    info = release_info(root)
    if type(build) is not int or not 1 <= build <= 9999:
        raise ValueError('Diagnostic build must be an integer between 1 and 9999')
    if build == info['build']:
        raise ValueError('Diagnostic build must differ from the pinned DMG build')
    info.update(build=build, driver_version=f'{info["version"]}+build.{build}',
                artifact_name=f'Saffire-development-{build}.zip')
    if len(info['driver_version']) > 31:
        raise ValueError('Release/build identifier exceeds the driver version field (31 characters)')
    return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--github-env', type=Path)
    args = parser.parse_args()
    try:
        info = release_info()
    except ValueError as error:
        parser.exit(2, str(error) + '\n')
    if args.github_env:
        with args.github_env.open('a') as output:
            output.write(f'RELEASE_VERSION={info["version"]}\nBUILD_NUMBER={info["build"]}\nDRIVER_VERSION={info["driver_version"]}\nMARKETING_VERSION={info["marketing_version"]}\nRELEASE_ASSET={info["artifact_name"]}\n')
    print(json.dumps(info))


if __name__ == '__main__': main()
