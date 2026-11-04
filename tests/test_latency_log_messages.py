"""Timing diagnostics must fit the actual fixed driver ring message field."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / 'driver-source' / 'ASFWDriver'


class LatencyLogMessageTests(unittest.TestCase):
    def test_all_timing_fields_fit_even_at_maximum_counter_values(self):
        wire = (DRIVER / 'Logging' / 'LogRing.hpp').read_text()
        capacity = int(re.search(r'char message\[(\d+)\]', wire)[1])
        source = (DRIVER / 'Audio' / 'DriverKit' / 'ASFWAudioDriverDirect.cpp').read_text()
        formats = re.findall(r'"(\[AudioLatency[^"\n]+)"', source)
        self.assertEqual(len(formats), 7)
        for message in formats:
            with self.subTest(message=message):
                # ASFW_LOG_RING_ONLY prepends the category inside message[].
                maximum = '[DirectAudio] ' + message.replace(
                    '%llu', str((1 << 64) - 1)).replace('%u', str((1 << 32) - 1))
                self.assertNotIn('%', maximum)
                self.assertLess(len(maximum.encode('utf-8')), capacity,
                                'A truncated timing row cannot support cursor correlation')

    def test_phase_recovery_row_fits_with_maximum_values(self):
        source = (DRIVER / 'Audio' / 'DriverKit' / 'ASFWAudioDriverZts.cpp').read_text()
        match = re.search(r'"(\[TxAlign\][^;]+?)",\s*alignedFrame', source)
        self.assertIsNotNone(match)
        message = ''.join(re.findall(r'"([^"\n]*)"', '"' + match[1] + '"'))
        message = message.replace('%llu','18446744073709551615').replace('%lld','-9223372036854775808').replace('%u','4294967295')
        self.assertNotIn('%',message)
        self.assertLess(len(('[DirectAudio] '+message).encode()),232)


if __name__ == '__main__':
    unittest.main()
