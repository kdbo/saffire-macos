#!/usr/bin/env python3
"""Regenerate typed Swift endpoint tables from reviewed original MixControl analysis."""
import json
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
TARGET=ROOT/'Sources/Shared/Models/SaffireModelCatalog.swift'
def q(value): return json.dumps(value,ensure_ascii=False)
def generate():
    lines=['enum SaffireEndpointCatalog {', '    static func endpoints(model: UInt32, bank: SaffireRateBank) -> SaffireEndpoints {', '        switch (model, bank) {']
    for model,filename in [(8,'pro24dsp'),(9,'pro14'),(18,'pro26'),(5,'pro40'),(222,'pro40d3'),(6,'ls56')]:
        data=json.loads((ROOT/'docs/saffire-models'/f'{filename}.json').read_text())
        for bank,suffix in [('low','48k'),('mid','96k'),('high','192k')]:
            if bank=='high' and model!=6:continue
            field='id_'+suffix
            def endpoints(key):
                result=[];seen=set()
                for e in data['router'][key]:
                    raw=e.get(field)
                    if raw is None or (e['type']==2 and e['idx']>=2):continue
                    value=int(raw,16)
                    if value in seen:continue
                    seen.add(value);result.append((value,e))
                return result
            src=endpoints('source_ids');dest=endpoints('destination_ids')
            lines.append(f'        case ({model}, .{bank}):')
            lines.append('            return .init(sources: [')
            for value,e in src:
                kind={0:'ANALOGUE',3:'DAW',5:'MIX',6:'OFF'}.get(e['type'],'DIGITAL')
                lines.append(f'                .init(id: 0x{value:02x}, name: {q(e["name"])}, kind: "{kind}", index: {e["idx"]}),')
            lines.append('            ], rows: [')
            for kind in [0,2,1,4]:
                values=[(v,e) for v,e in dest if e['type']==kind]
                for pos in range(0,len(values),2):
                    pair=values[pos:pos+2];e=pair[0][1];idx=e['idx']
                    if kind==0:name='Monitor 1 / 2' if idx==0 else f'Line {idx+1} / {idx+2}'
                    elif kind==2:name='S/PDIF'
                    elif kind==4:name='Loopback'
                    elif '.' in e['name']:
                        port,ch=e['name'].rsplit('.',1);name=f'{port} · {ch}/{int(ch)+1}'
                    else:name=f'ADAT · {idx+1}/{idx+2}'
                    ids=', '.join(f'0x{v:02x}' for v,_ in pair)
                    lines.append(f'                .init(name: {q(name)}, destinations: [{ids}], analog: {str(kind==0).lower()}),')
            ids=', '.join(f'0x{v:02x}' for v,e in dest if e['type']!=6)
            capture=sum(1 for _,e in dest if e['type'] in [3,4])
            lines.append(f'            ], destinations: [{ids}], capture: {capture})')
    lines += ['        case (7, .low), (7, .mid):', '            let sources = SaffireLabels.sources.filter { bank.allows(source: $0.0) }.map { id, name in', '                SaffirePanelSource(id: id, name: name, kind: (0xb0...0xb7).contains(id) ? "DAW" : ((0x20...0x2f).contains(id) ? "MIX" : ((0x40...0x43).contains(id) ? "ANALOGUE" : "DIGITAL")), index: (0xb0...0xb7).contains(id) ? Int(id-0xb0) : ((0x20...0x2f).contains(id) ? Int(id-0x20) : 0))', '            }', '            let rows: [SaffirePanelRouteRow] = [', '                .init(name: "Monitor 1 / 2", destinations: [0x40,0x41], analog: true),', '                .init(name: "Line 3 / 4 · Headphones", destinations: [0x42,0x43], analog: true),', '                .init(name: "Line 5 / 6", destinations: bank == .mid ? [0x48,0x49] : [0x44,0x45], analog: true),', '                .init(name: "S/PDIF", destinations: [0x06,0x07], analog: false),', '                .init(name: "Loopback", destinations: bank.loopbackDestinations, analog: false)]', '            return .init(sources: sources, rows: rows, destinations: Set(rows.flatMap(\\.destinations)).union((0..<18).map(SaffireConsole.inputDestination)), capture: bank.captureChannels)', '        default: return .init(sources: [], rows: [], destinations: [], capture: 0)', '        }', '    }', '}']
    return '\n'.join(lines)+'\n'
if __name__=='__main__':
    prefix=TARGET.read_text().split('// BEGIN GENERATED ENDPOINTS')[0]
    TARGET.write_text(prefix+'// BEGIN GENERATED ENDPOINTS\n'+generate())
