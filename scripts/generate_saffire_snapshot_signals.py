"""Generate original MixControl snapshot signal maps from reviewed evidence."""
from pathlib import Path
import json
root=Path(__file__).resolve().parents[1]
p=root/'Sources/Shared/Models/SaffireSnapshotSignals.swift'
lines=['// Original MixControl SigSpec -> EAP endpoint IDs from reviewed analysis.','// Regenerate with scripts/generate_saffire_snapshot_signals.py.','import Foundation','enum SaffireSnapshotSignals {','    static func table(model: UInt32, bank: SaffireRateBank, source: Bool) -> [Int: UInt8] {','        switch (model, bank, source) {']
for model,name in [(7,'pro24-snapshot'),(8,'pro24dsp'),(9,'pro14'),(18,'pro26'),(5,'pro40'),(222,'pro40d3'),(6,'ls56')]:
 file=(root/'tests/fixtures/saffire-pro24-snapshot-signals.json') if model==7 else root/'docs/saffire-models'/f'{name}.json'
 if not file.exists():
  print('missing',file);continue
 d=json.loads(file.read_text())
 for bank,key in [('low','id_48k'),('mid','id_96k'),('high','id_192k')]:
  if bank=='high' and model!=6:continue
  for source in [True,False]:
   entries={e['type']*256+e['idx']:int(e[key],16) for e in d['router']['source_ids' if source else 'destination_ids'] if e.get(key) is not None and not(e['type']==2 and e['idx']>=2)}
   lines+= [f'        case ({model}, .{bank}, {str(source).lower()}): return ['+', '.join(f'{k}: 0x{v:02x}' for k,v in sorted(entries.items()))+']']
lines+=['        default: return [:]','        }','    }','}'];p.write_text('\n'.join(lines)+'\n')
