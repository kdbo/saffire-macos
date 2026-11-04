# Building

## Requirements

- Xcode with the macOS and DriverKit SDKs.
- XcodeGen 2.44 or later.
- Python 3 and CMake for build tooling and host tests.
- Swift package dependencies declared in `build-support/project.yml`.

The product targets macOS 15 and DriverKit 24. Release driver builds include
standard arm64 and x86_64 architectures.

## Prepare sources

```sh
git submodule update --init --recursive
python3 scripts/prepare.py --verify-parity
```

The preparation script assembles `driver-source/` from the pinned driver and
the product sources. It verifies dependency revisions, overlay hashes and
source contents. Changes belong in `Apps/`, `Sources/` or `build-support/`;
`driver-source/` is generated output.

After changing composition inputs, `--refresh` regenerates the tree and moves
the previous output aside. `--check` checks a prepared tree without rebuilding
it. The overlay mapping and hashes live in `config/source-layout.json`.

## Tests

```sh
python3 -m unittest discover -s tests -v
python3 scripts/test_saffire_mixer.py
python3 scripts/test_driver_log_export.py
```

The Swift tests exercise production models and transactions using an in-memory
transport. Physical audio and MIDI behavior requires hardware testing.

## Unsigned driver build

```sh
python3 scripts/build_driver_local.py --xcodegen /path/to/xcodegen
```

This builds the driver locally and checks architectures and optional API
imports. The output is under `build/local-driver/`. It does not install or
package the driver.

The full Xcode project is generated from `driver-source/project.yml`. It has
Control Panel, Driver Installer and Diagnostics targets. Installing a driver
requires an appropriately signed extension and provisioning profile.

## VRM resources

VRM processing requires coefficient resources that are not included in this
source tree. With a matching asset checkout available locally:

```sh
python3 scripts/stage_vrm_assets.py --engine /path/to/assets-checkout --require-clean
python3 scripts/prepare.py --refresh --verify-parity
```

The asset revision and checksums are defined in `config/vrm-assets.json`.
Staged resources remain under ignored build output. Distribution packaging
checks the bundled resources and their provenance.
