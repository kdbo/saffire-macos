#!/usr/bin/env python3
"""Validate/stage private VRM assets, or verify them in a compiled app. No downloads."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
CONFIG=ROOT/'config/vrm-assets.json'
FILES=('vrm.dat','vrm.xml')
PROVENANCE='asset-source.json'

def load_config(path=CONFIG):
    config=json.loads(Path(path).read_text())
    if (config.get('repository')!='kdbo/vrm-engine' or
        not re.fullmatch(r'[0-9a-f]{40}',config.get('revision','')) or
        set(config.get('sha256',{}))!=set(FILES) or
        not all(re.fullmatch(r'[0-9a-f]{64}',v) for v in config['sha256'].values())):
        raise ValueError('VRM config requires the private source, a full commit and both SHA-256 hashes.')
    return config

def read_assets(directory,config):
    assets={name:(Path(directory)/name).read_bytes() for name in FILES}
    for name,data in assets.items():
        if hashlib.sha256(data).hexdigest()!=config['sha256'][name]:
            raise ValueError(f'Unexpected {name} hash; no assets were accepted.')
    return assets

def verify_assets(directory,config=None,require_clean=True):
    config=load_config() if config is None else config
    read_assets(directory,config)
    metadata=json.loads((Path(directory)/PROVENANCE).read_text())
    if (metadata.get('source_repository')!=config['repository'] or
        metadata.get('source_revision')!=config['revision'] or
        metadata.get('sha256')!=config['sha256'] or
        not isinstance(metadata.get('source_assets_uncommitted'),bool) or
        (require_clean and metadata['source_assets_uncommitted'])):
        raise ValueError('VRM asset provenance differs from the pinned clean source.')
    return metadata

def verify_bundle(app):
    return verify_assets(Path(app)/'Contents/Resources/VRM')

def stage(engine,output,config=None,require_clean=False):
    config=load_config() if config is None else config
    engine,output=Path(engine),Path(output)
    assets=read_assets(engine/'assets',config)
    revision=subprocess.check_output(['git','-C',str(engine),'rev-parse','HEAD'],text=True).strip()
    if revision!=config['revision']:
        raise ValueError('VRM checkout differs from config/vrm-assets.json revision.')
    dirty=bool(subprocess.check_output(['git','-C',str(engine),'status','--porcelain','--','assets/vrm.dat','assets/vrm.xml'],text=True).strip())
    if require_clean and dirty:
        raise ValueError('CI requires committed, clean VRM assets.')
    for name,data in assets.items():
        target=output/name
        if target.exists() and target.read_bytes()!=data:
            raise ValueError(f'Preserving different existing {target}; no files were staged.')
    metadata={'source_repository':config['repository'],'source_revision':revision,
              'source_assets_uncommitted':dirty,'sha256':config['sha256']}
    output.mkdir(parents=True,exist_ok=True)
    for name,data in assets.items(): (output/name).write_bytes(data)
    (output/PROVENANCE).write_text(json.dumps(metadata,indent=2)+'\n')
    verify_assets(output,config,require_clean)
    return metadata

def check_public_source():
    tracked=subprocess.check_output(['git','-C',str(ROOT),'ls-files','-z'],text=True).split('\0')
    if any(Path(p).name in FILES for p in tracked if p):
        raise ValueError('Vendor VRM files must not be tracked in the Saffire code repository.')

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    mode=parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--engine',type=Path,help='Local checkout of kdbo/vrm-engine')
    mode.add_argument('--verify-bundle',type=Path,help='Compiled .app to validate before signing/packaging')
    mode.add_argument('--print-ref',action='store_true',help='Print the pinned private source commit')
    parser.add_argument('--output',type=Path,default=ROOT/'build/private-vrm')
    parser.add_argument('--require-clean',action='store_true')
    args=parser.parse_args()
    try:
        config=load_config()
        if args.print_ref: print(config['revision']);return
        check_public_source()
        metadata=(verify_bundle(args.verify_bundle) if args.verify_bundle else
                  stage(args.engine,args.output,config,args.require_clean))
        print(f"Verified VRM assets: {metadata['source_repository']}@{metadata['source_revision']}")
    except (OSError,ValueError,subprocess.CalledProcessError) as error:
        parser.exit(1,f'VRM asset validation failed: {error}\n')

if __name__=='__main__':main()
