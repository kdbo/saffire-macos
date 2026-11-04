"""Numeric timing diagnostics must fit the actual fixed driver ring field."""
from pathlib import Path
import ast
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / 'driver-source' / 'ASFWDriver'
PRODUCER = DRIVER / 'Audio/DriverKit/ASFWAudioDriverTxProducer.cpp'


def formats(source, marker):
    pattern = r'"(\[(?:' + marker + r')\][^"\n]*)"'
    for match in re.finditer(pattern, source):
        block = re.match(r'(?:"(?:\\.|[^"\\])*"\s*)+', source[match.start():])
        yield ''.join(ast.literal_eval(part) for part in re.findall(r'"(?:\\.|[^"\\])*"', block[0]))


def maximum_row(message):
    for spec, value in (('%016llx', 'f' * 16), ('%llu', str(2**64 - 1)),
                        ('%lld', str(-2**63)), ('%u', str(2**32 - 1))):
        message = message.replace(spec, value)
    return '[DirectAudio] ' + message


class LatencyLogMessageTests(unittest.TestCase):
    def check_budget(self, messages):
        capacity = int(re.search(r'char message\[(\d+)\]', (DRIVER / 'Logging/LogRing.hpp').read_text())[1])
        self.assertTrue(messages, 'Expected timing rows were not found')
        for message in messages:
            with self.subTest(message=message):
                maximum = maximum_row(message)
                self.assertNotIn('%', maximum, 'An unhandled format needs an explicit bound')
                self.assertLess(len(maximum.encode()), capacity)

    def test_correlation_and_preparation_rows_fit_at_type_limits(self):
        source = PRODUCER.read_text()
        messages = list(formats(source, r'AudioTiming\w*|TxPrep(?:Rx|Latency|Wakes)?'))
        self.check_budget(messages)
        for message in messages:
            self.assertIn('sample=%llu', message, 'Split observations need a common sample id')

    def test_alignment_and_stall_rows_fit_at_type_limits(self):
        source = PRODUCER.read_text()
        self.check_budget(list(formats(source, r'TxAlign|TxPrepStall(?:Client)?')))
        for message in formats(source, r'TxPrepStall(?:Client)?'):
            self.assertIn('wake=%llu', message)


if __name__ == '__main__':
    unittest.main()
