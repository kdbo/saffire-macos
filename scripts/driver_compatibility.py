"""Reject known Sequoia-incompatible driver slices and strong optional imports."""
import subprocess

RESTORATION_SYMBOLS = (
    '__ZN17IOUserAudioDevice29SetWantsStreamFormatsRestoredEb',
    '__ZN22IOUserAudioClockDevice24SetWantsControlsRestoredEb',
)


def validate_driver(binary):
    binary = str(binary)
    actual = set(subprocess.check_output(['lipo', '-archs', binary], text=True).split())
    if 'arm64e' in actual:
        raise ValueError('Driver must not contain arm64e: macOS may select the preview ABI')
    missing = {'x86_64', 'arm64'} - actual
    if missing:
        raise ValueError('Missing driver architectures: ' + ', '.join(sorted(missing)))
    for architecture in ('x86_64', 'arm64'):
        imports = subprocess.check_output(
            ['nm', '-arch', architecture, '-m', '-u', binary], text=True)
        for line in imports.splitlines():
            if any(symbol in line.split() for symbol in RESTORATION_SYMBOLS):
                if 'weak' not in line.split():
                    raise ValueError(f'{architecture}: optional AudioDriverKit restoration API '
                                     f'is strongly imported: {line.strip()}')
    # This checks two known missing exports, not the entire platform API surface.
    # A method omitted by dead stripping does not require a weak import.
