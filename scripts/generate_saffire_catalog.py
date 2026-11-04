#!/usr/bin/env python3
"""Regenerate typed Swift endpoint tables from reviewed original MixControl analysis."""
import json
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
TARGET=ROOT/'Sources/Shared/Models/SaffireModelCatalog.swift'
MIXER=ROOT/'Sources/Shared/Models/SaffireMixerModels.swift'
MODELS=ROOT/'Devices/Saffire'
def pro24(): return json.loads((MODELS/'pro24.json').read_text())
def q(value): return json.dumps(value,ensure_ascii=False)
def generate():
    lines=['enum SaffireEndpointCatalog {', '    static func endpoints(model: UInt32, bank: SaffireRateBank) -> SaffireEndpoints {', '        switch (model, bank) {']
    for model,filename in [(8,'pro24dsp'),(9,'pro14'),(18,'pro26'),(5,'pro40'),(222,'pro40d3'),(6,'ls56')]:
        data=json.loads((MODELS/f'{filename}.json').read_text())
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
    data=pro24()
    for bank,suffix,band in [('low','48k','32-48k'),('mid','96k','88.2-96k')]:
        lines.append(f'        case ({data["identity"]["model_id"]}, .{bank}):')
        lines.append('            return .init(sources: [')
        for source in data['router']['source_ids']:
            raw=source['id_'+suffix]
            if raw is None: continue
            lines.append(f'                .init(id: {raw}, name: {q(source["name"])}, kind: {q(source["kind"])}, index: {source["index"]}),')
        lines.append('            ], rows: [')
        destinations=set(int(raw,16) for raw in data['router']['mixer_destinations'])
        for row in data['router']['rows']:
            ids=row['destinations_'+suffix]
            destinations.update(int(raw,16) for raw in ids)
            lines.append(f'                .init(name: {q(row["name"])}, destinations: [{", ".join(ids)}], analog: {str(row["analog"]).lower()}),')
        ids=', '.join(f'0x{raw:02x}' for raw in sorted(destinations))
        capture=data['stream_geometry']['per_band'][band]['capture_total']
        lines.append(f'            ], destinations: [{ids}], capture: {capture})')
    lines += ['        default: return .init(sources: [], rows: [], destinations: [], capture: 0)', '        }', '    }', '}']
    return '\n'.join(lines)+'\n'
if __name__=='__main__':
    prefix=TARGET.read_text().split('// BEGIN GENERATED ENDPOINTS')[0]
    data=pro24();hardware=data['hardware']
    import re
    record=(f'        .init(id: {data["identity"]["model_id"]}, name: {q(data["display_name"])}, '
            f'analogOutputs: {hardware["analog_outputs"]}, selectableMixes: {hardware["selectable_mixes"]}, '
            f'outputBase: {hardware["output_base"]}, inputBase: {hardware["input_base"]}, noticeOffset: {hardware["notice_offset"]}),')
    prefix=re.sub(r'^        \.init\(id: 7,.*$',lambda _:record,prefix,flags=re.M)
    TARGET.write_text(prefix+'// BEGIN GENERATED ENDPOINTS\n'+generate())
    text=MIXER.read_text();start=text.index('enum SaffireLabels {')+len('enum SaffireLabels {\n')
    end=text.index('    static func source(',start)
    labels=['    // Generated from Devices/Saffire/pro24.json.',
            '    static let outputs = ['+', '.join(q(name) for name in hardware['output_names'])+']',
            '    static let sources: [(UInt8, String)] = [']
    labels += [f'        ({source["id_48k"]}, {q(source["name"])}),' for source in data['router']['source_ids']]
    labels += ['    ]','']
    MIXER.write_text(text[:start]+'\n'.join(labels)+text[end:])
