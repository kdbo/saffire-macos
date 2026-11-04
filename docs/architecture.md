# Architecture

## Applications

`Apps/ControlPanel` launches the mixer and device controls. Shared SwiftUI views
and their state models live in `Sources/Shared/Views` and `ViewModels`.
`Apps/DriverInstaller` manages DriverKit extension installation and activation.
`Apps/Diagnostics` provides device discovery, register inspection, logs and
protocol diagnostics.

## Driver communication

`Sources/Shared/DriverConnector*` implements discovery, connection state and
requests to the driver user client. Saffire-specific register transactions and
DSP controls are implemented by the Saffire connector extensions. `CoreAudio`
tracks the macOS audio device state, including sample-rate changes.

## Device models

`Devices/Saffire` describes model capabilities. The generated model catalog and
mixer/DSP models in `Sources/Shared/Models` translate those capabilities into
controls, routing and transactions.

## Driver and build composition

`vendor/asfirewire` contains the FireWire, audio and MIDI driver. Its revision
is pinned by the Git submodule and `config/upstream.lock.json`. Product-specific
bundle metadata, entitlements and Xcode targets live in `build-support`.

`scripts/prepare.py` assembles a build tree from these inputs. Source origin
records and hashes in `config` support reproducible preparation and detection
of unexpected changes. Generated sources and build products are excluded from
version control.
