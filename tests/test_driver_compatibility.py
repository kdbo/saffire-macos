"""Package gates for the known Sequoia architecture/API regressions."""
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from driver_compatibility import RESTORATION_SYMBOLS, validate_driver


class DriverCompatibilityTests(unittest.TestCase):
    def run_validation(self, architectures='x86_64 arm64', strong_arch=None, strong_symbol=None):
        def output(command, **kwargs):
            if command[0] == 'lipo':
                return architectures
            arch = command[command.index('-arch') + 1]
            return '\n'.join('(undefined) ' +
                             ('' if arch == strong_arch and symbol == strong_symbol else 'weak ') +
                             'external ' + symbol + ' (from AudioDriverKit)'
                             for symbol in RESTORATION_SYMBOLS)
        with mock.patch('driver_compatibility.subprocess.check_output', side_effect=output):
            validate_driver('driver')

    def test_universal_driver_with_weak_imports_is_accepted(self):
        self.run_validation()

    def test_preview_slice_is_rejected_even_with_standard_arm64_present(self):
        with self.assertRaisesRegex(ValueError, 'must not contain arm64e'):
            self.run_validation('x86_64 arm64 arm64e')

    def test_missing_required_slice_is_rejected(self):
        for arches in ('x86_64', 'arm64'):
            with self.subTest(arches=arches), self.assertRaisesRegex(ValueError, 'Missing driver architectures'):
                self.run_validation(arches)

    def test_each_method_must_be_weak_in_each_architecture(self):
        for arch in ('x86_64', 'arm64'):
            for symbol in RESTORATION_SYMBOLS:
                with self.subTest(arch=arch, symbol=symbol), self.assertRaisesRegex(ValueError, 'strongly imported'):
                    self.run_validation(strong_arch=arch, strong_symbol=symbol)

    def test_unused_dead_stripped_methods_need_no_import(self):
        with mock.patch('driver_compatibility.subprocess.check_output',
                        side_effect=['x86_64 arm64', '', '']):
            validate_driver('driver')
