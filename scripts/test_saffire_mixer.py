#!/usr/bin/env python3
"""Compile real Pro 24 mixer code against a memory-only FireWire transport."""
from pathlib import Path
import argparse
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'driver-source' / 'ASFW'
MODEL = APP / 'Models' / 'SaffireMixerModels.swift'
CATALOG = APP / 'Models' / 'SaffireModelCatalog.swift'
DSP = [APP / 'Models' / (name + '.swift') for name in ['SaffireDSPMath', 'SaffireEffectsModels', 'SaffireEffectsCodec', 'SaffireEffectsSnapshot', 'SaffireVRMLibrary']]
COMMON = [APP / 'ViewModels' / 'DiceRegisterModel.swift', MODEL, CATALOG, *DSP,
          APP / 'Models' / 'SaffireAudioSettingsModels.swift',
          APP / 'Models' / 'SaffireLiveGain.swift', APP/'Models'/'SaffirePFLSession.swift', APP/'Models'/'SaffireSnapshotFile.swift', APP/'Models'/'SaffireSnapshotSignals.swift',
          APP / 'Models' / 'SaffireDcp.swift', APP / 'DriverConnector+SaffireDcp.swift',
          APP / 'DriverConnector+Saffire.swift', APP / 'DriverConnector+SaffireDSP.swift', APP / 'DriverTransactionCompletions.swift',
          ROOT / 'tests' / 'saffire_mixer_transactions.swift']


def main():
    with tempfile.TemporaryDirectory(prefix='saffire-mixer-tests-') as directory:
        target = Path(directory)
        cases = [
            ('async-message', [APP/'DriverConnectorAsyncMessage.swift', ROOT/'tests/driver_connector_async_message.swift'], []),
            ('transaction-completions', [APP/'DriverTransactionCompletions.swift', ROOT/'tests/driver_transaction_completions.swift'], []),
            ('connector-log', [APP / 'DriverConnectorLogStore.swift', APP / 'Models' / 'BoundedDeque.swift',
                               ROOT / 'tests' / 'driver_connector_log_forwarding.swift'], []),
            ('connector-errors', [APP / 'DriverConnectorErrorState.swift',
                                  ROOT / 'tests' / 'driver_connector_error_state.swift'], []),
            ('live-io', [APP / 'DriverConnector+LegacyIO.swift',
                         ROOT / 'tests' / 'driver_connector_live_io.swift'], []),
            ('unit-group', [APP / 'DriverConnector+SaffireUnitGroup.swift',
                            APP / 'Models' / 'SaffireAudioSettingsModels.swift',
                            ROOT / 'tests' / 'saffire_unit_group.swift'], []),
            ('discovery-io', [APP / 'Models' / 'DriverConnectorModels.swift',
                              APP / 'DriverConnectorTransport.swift', APP / 'DriverConnector+Discovery.swift',
                              ROOT / 'tests' / 'driver_connector_discovery_io.swift'], []),
            ('wire', [MODEL, APP/'Models/SaffireSnapshotSignals.swift', *DSP, ROOT / 'tests' / 'saffire_mixer_wire.swift'], []),
            ('dcp', [MODEL, APP/'Models/SaffireSnapshotSignals.swift', *DSP, APP/'Models/SaffireDcp.swift', ROOT/'tests'/'saffire_dcp.swift'], []),
            ('transactions', COMMON, []),
            ('dsp-transactions', COMMON + [ROOT / 'tests' / 'saffire_dsp_transactions.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('vrm-transactions', COMMON + [APP/'Models'/'SaffireEffectsStore.swift',ROOT / 'tests' / 'saffire_vrm_transactions.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('effects-state', COMMON + [APP/'Models'/'SaffireEffectsStore.swift',ROOT/'tests'/'saffire_effects_store.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('dsp-math', [APP/'Models'/'SaffireDSPMath.swift',ROOT/'tests'/'saffire_dsp_math.swift'], []),
            ('live-gain', COMMON + [ROOT / 'tests' / 'saffire_live_gain.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('audio-settings', COMMON + [APP / 'CoreAudio' / 'SaffireSampleRateObserver.swift',
                                        ROOT / 'tests' / 'saffire_audio_settings.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('viewmodel', COMMON + [APP / 'CoreAudio' / 'SaffireSampleRateObserver.swift',
                                   APP / 'Models' / 'SaffireEffectsStore.swift', APP / 'ViewModels' / 'SaffireMixerViewModel.swift',
                                   ROOT / 'tests' / 'saffire_mixer_viewmodel.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('snapshot-editor', COMMON + [APP/'CoreAudio/SaffireSampleRateObserver.swift', APP/'Models/SaffireEffectsStore.swift', APP/'ViewModels/SaffireMixerViewModel.swift', ROOT/'tests/saffire_snapshot_viewmodel.swift'], ['-D','MIXER_VIEWMODEL_TEST']),
            ('snapshot', COMMON + [ROOT/'tests'/'saffire_snapshot.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
            ('console', COMMON + [APP / 'CoreAudio' / 'SaffireSampleRateObserver.swift',
                                 APP / 'Models' / 'SaffireEffectsStore.swift', APP / 'ViewModels' / 'SaffireMixerViewModel.swift',
                                 ROOT / 'tests' / 'saffire_console.swift'], ['-D', 'MIXER_VIEWMODEL_TEST']),
        ]
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument('--case', action='append', choices=[case[0] for case in cases],
                            help='Run only the selected suite; repeat to select several. By default all suites run.')
        selected = parser.parse_args().case
        for name, sources, flags in cases:
            if selected and name not in selected: continue
            print(f'Building {name}', flush=True)
            binary = target / name
            subprocess.run(['swiftc', '-swift-version', '5', '-module-cache-path', str(target / 'cache'),
                            *flags, *map(str, sources), '-o', str(binary)], check=True, timeout=180)
            subprocess.run([str(binary)]+([str(ROOT/'tests/fixtures/saffire-snapshot-oracle.json')] if name=='snapshot' else [])+([str(ROOT/'tests/fixtures/saffire-dsp-oracle.json')] if name=='dsp-math' else []), check=True, timeout=30)


if __name__ == '__main__':
    main()
