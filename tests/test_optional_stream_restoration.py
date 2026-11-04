"""Exercise the actual weak import against present and missing runtime exports."""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / 'driver-source/ASFWDriver/Audio/DriverKit/OptionalAudioRestoration.hpp'


@unittest.skipUnless(platform.system() == 'Darwin' and shutil.which('xcrun'), 'Requires Darwin dyld')
class OptionalStreamRestorationTests(unittest.TestCase):
    def test_runtime_with_and_without_optional_method(self):
        compiler = subprocess.check_output(['xcrun', '--find', 'clang++'], text=True).strip()
        sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
        with tempfile.TemporaryDirectory(prefix='saffire-optional-api-') as temp:
            root = Path(temp)
            library = root / 'libRestoration.dylib'
            implementation = root / 'implementation.cpp'
            implementation.write_text('''
class IOUserAudioDevice { public: void SetWantsStreamFormatsRestored(bool); };
class IOUserAudioClockDevice { public: void SetWantsControlsRestored(bool); };
static bool formatCalled = false, controlCalled = false;
void IOUserAudioDevice::SetWantsStreamFormatsRestored(bool enabled) {
    formatCalled = !enabled;
}
void IOUserAudioClockDevice::SetWantsControlsRestored(bool enabled) {
    controlCalled = !enabled;
}
extern "C" bool WasCalled() { return formatCalled && controlCalled; }
''')
            base = [compiler, '-std=c++17', '-isysroot', sdk]
            def build_library():
                subprocess.run(base + ['-dynamiclib', str(implementation), '-install_name', str(library),
                                       '-o', str(library)], check=True, capture_output=True, text=True)
            build_library()
            main = root / 'main.cpp'
            main.write_text('#include "' + str(HEADER) + '"\n' + '''
class IOUserAudioDevice { public: void SetWantsStreamFormatsRestored(bool); };
class IOUserAudioClockDevice { public: void SetWantsControlsRestored(bool); };
extern "C" bool WasCalled();
int main(int argc, char**) {
    IOUserAudioDevice device;
    IOUserAudioClockDevice clock;
    bool available = ASFW::Audio::DriverKit::DisableStreamFormatRestoration(
        &device);
    bool controlsAvailable = ASFW::Audio::DriverKit::DisableControlRestoration(
        &clock);
    if (argc == 1) return available && controlsAvailable && WasCalled() ? 0 : 1;
    return !available && !controlsAvailable && !WasCalled() ? 0 : 2;
}
''')
            executable = root / 'probe'
            subprocess.run(base + [str(main), str(library), '-o', str(executable)],
                           check=True, capture_output=True, text=True)
            subprocess.run([str(executable)], check=True, capture_output=True, text=True)
            # Replace the runtime with an older export set, after linking the client.
            implementation.write_text('extern "C" bool WasCalled() { return false; }\n')
            build_library()
            subprocess.run([str(executable), 'missing'], check=True, capture_output=True, text=True)


if __name__ == '__main__':
    unittest.main()
