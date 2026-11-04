# Saffire macOS

macOS software for Focusrite Saffire FireWire audio interfaces, built on
[ASFireWire](https://github.com/mrmidi/ASFireWire).

The project provides a Control Panel for mixer, routing and DSP settings,
a Driver Installer, and a Diagnostics application. Device capabilities vary
by model; the model definitions are in `Devices/Saffire`.

## Source layout

- `Apps/`: Control Panel, Driver Installer and Diagnostics entry points.
- `Sources/Shared/`: driver communication, mixer/DSP models and shared UI.
- `Devices/Saffire/`: device model definitions.
- `Resources/`: application artwork and third-party license texts.
- `vendor/asfirewire/`: pinned FireWire, audio and MIDI driver submodule.
- `build-support/`: XcodeGen project specification and driver configuration.
- `config/`: product version, dependency pins and build configuration.
- `scripts/`: source preparation, build, test and packaging tools.
- `tests/`: application, protocol and build-tool tests.

See [Building](docs/building.md), [Architecture](docs/architecture.md),
[Open source](OPEN_SOURCE.md) and [TODO](TODO.md).
