#!/usr/bin/env python3
"""Exercise the real log view model without DriverKit, a device or a user client."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'driver-source' / 'ASFW'


def main():
    with tempfile.TemporaryDirectory(prefix='saffire-log-export-') as directory:
        target = Path(directory)
        # Models remain embedded in the connector file. Read the production
        # definitions; only the connector implementation is replaced by memory IO.
        models = (APP / 'DriverConnector+LogRing.swift').read_text().split('extension ASFWDriverConnector', 1)
        assert len(models) == 2
        source = target / 'LogModels.swift'
        source.write_text(models[0])
        sources = [source, *[APP / 'Models' / name for name in (
            'ASFWLogCategoryCatalog.swift', 'ASFWLogCategoryDescriptor.swift',
            'ASFWLogCategoryPreset.swift', 'BoundedDeque.swift')],
            APP / 'ViewModels' / 'DriverLogViewModel.swift', ROOT / 'tests' / 'driver_log_export.swift']
        binary = target / 'log-export'
        subprocess.run(['swiftc', '-swift-version', '5', '-module-cache-path', str(target / 'cache'),
                        *map(str, sources), '-o', str(binary)], check=True, timeout=180)
        subprocess.run([str(binary)], check=True, timeout=30)


if __name__ == '__main__':
    main()
