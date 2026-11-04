"""Check reproducible catalog generation and the Pro 24 JSON input boundary."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ModelCatalogGenerationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        for directory in ('scripts', 'Sources/Shared/Models', 'Devices/Saffire'):
            (self.root / directory).mkdir(parents=True)
        for path in [ROOT / 'scripts/generate_saffire_catalog.py',
                     * (ROOT / 'Devices/Saffire').glob('*.json'),
                     ROOT / 'Sources/Shared/Models/SaffireModelCatalog.swift',
                     ROOT / 'Sources/Shared/Models/SaffireMixerModels.swift']:
            shutil.copy2(path, self.root / path.relative_to(ROOT))

    def generate(self):
        subprocess.run([sys.executable, str(self.root / 'scripts/generate_saffire_catalog.py')], check=True)

    def test_checked_in_swift_matches_model_definitions(self):
        files = [Path('Sources/Shared/Models') / name for name in
                 ('SaffireModelCatalog.swift', 'SaffireMixerModels.swift')]
        before = {path: (self.root / path).read_bytes() for path in files}
        self.generate()
        for path in files:
            self.assertEqual(before[path], (self.root / path).read_bytes(), str(path))

    def test_pro24_labels_routes_and_hardware_are_read_from_json(self):
        path = self.root / 'Devices/Saffire/pro24.json'
        data = json.loads(path.read_text())
        data['display_name'] = 'Pro 24 fixture'
        data['hardware']['notice_offset'] = '0x70'
        data['hardware']['output_names'][0] = 'Output fixture'
        data['router']['source_ids'][0]['name'] = 'Source fixture'
        data['router']['rows'][0]['destinations_96k'] = ['0x50', '0x51']
        path.write_text(json.dumps(data))
        self.generate()
        catalog = (self.root / 'Sources/Shared/Models/SaffireModelCatalog.swift').read_text()
        mixer = (self.root / 'Sources/Shared/Models/SaffireMixerModels.swift').read_text()
        self.assertIn('name: "Pro 24 fixture"', catalog)
        self.assertIn('noticeOffset: 0x70', catalog)
        self.assertIn('destinations: [0x50, 0x51]', catalog)
        self.assertIn('"Output fixture"', mixer)
        self.assertIn('(0xf0, "Source fixture")', mixer)
