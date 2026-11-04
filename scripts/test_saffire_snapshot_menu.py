#!/usr/bin/env python3
"""Check native SwiftUI File-menu reactivity in a logged-in macOS GUI session."""
from pathlib import Path
import os
import plistlib
import subprocess
import tempfile

from test_saffire_mixer import APP, COMMON, ROOT


def main():
    # A locked desktop cannot activate a native window or track its menus.
    try:
        session = plistlib.loads(subprocess.check_output(
            ['/usr/sbin/ioreg', '-n', 'Root', '-d', '1', '-a'], stderr=subprocess.DEVNULL))
        if any(item.get('IOConsoleLocked', False) for item in session):
            raise SystemExit('Unlock the macOS desktop before running the native File-menu test.')
    except (OSError, subprocess.CalledProcessError, plistlib.InvalidFileException):
        pass
    with tempfile.TemporaryDirectory(prefix='saffire-snapshot-menu-') as directory:
        target = Path(directory)
        app = target / 'Snapshot Menu Test.app'
        binary = app / 'Contents/MacOS/SnapshotMenuTest'
        binary.parent.mkdir(parents=True)
        with (app / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump(dict(CFBundleIdentifier='be.kdbo.saffire.snapshot-menu-test',
                               CFBundleName='Snapshot Menu Test',
                               CFBundleExecutable=binary.name, CFBundlePackageType='APPL',
                               LSUIElement=False, NSHighResolutionCapable=True), stream)
        sources = COMMON + [APP/'CoreAudio/SaffireSampleRateObserver.swift',
                            APP/'Models/SaffireEffectsStore.swift',
                            APP/'ViewModels/SaffireMixerViewModel.swift',
                            APP/'Views/SaffireSnapshotCommands.swift',
                            ROOT/'tests/saffire_snapshot_menu.swift']
        env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
        print('Building native File-menu regression app', flush=True)
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-D', 'MIXER_VIEWMODEL_TEST',
                        '-whole-module-optimization', '-Onone', '-module-cache-path', '/private/tmp/saffire-snapshot-menu-module-cache', *map(str, sources),
                        '-o', str(binary)], env=env, check=True, timeout=180)
        stdout, stderr = target/'menu.stdout', target/'menu.stderr'
        subprocess.run(['/usr/bin/open', '-F', '-n', '-W', '--stdout', str(stdout),
                        '--stderr', str(stderr), str(app)], env=env, check=True, timeout=30)
        output = stdout.read_text() if stdout.exists() else ''
        errors = stderr.read_text() if stderr.exists() else ''
        print(output, end='')
        if 'Native File menu passed ' not in output:
            raise RuntimeError(errors or 'The native menu test did not complete.')


if __name__ == '__main__':
    main()
