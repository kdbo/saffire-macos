#!/usr/bin/env python3
"""Compose pinned driver and product sources without editing either checkout."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import uuid
import stage_vrm_assets as vrm

ROOT = Path(__file__).resolve().parents[1]
METADATA = 'PREPARED_FROM.json'
# Non-runtime cleanup is explicit. No driver/app/test source is allowlisted.
CLEANUP_FILES = {'.DS_Store', 'README.md', 'AGENTS.md', 'CLAUDE.md', 'GEMINI.md',
                 'Resources/VRM/README.md'}
CLEANUP_DIRS = ('.github/', '.vscode/', 'skills/')


def git(repo, *args):
    return subprocess.check_output(['git', '-C', str(repo), *args])


def safe_path(path):
    p = PurePosixPath(path)
    if p.is_absolute() or not p.parts or any(x in ('..', '.git') for x in p.parts):
        raise ValueError('Unsafe source path: ' + path)
    return p


def entries(repo, ref):
    result = {}
    for record in git(repo, 'ls-tree', '-rz', ref).split(b'\0'):
        if not record: continue
        info, path = record.split(b'\t', 1)
        mode, kind, blob = info.decode().split()
        path = path.decode(); safe_path(path)
        if kind != 'blob': raise ValueError('Unexpected nested submodule: ' + path)
        result[path] = dict(mode=mode, blob=blob, type=kind)
    return result


def read_file(path):
    if path.is_symlink(): return os.readlink(path).encode()
    return path.read_bytes()


def write_file(path, data, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    if mode == '120000':
        # All imported symlinks must remain inside the generated tree.
        target = PurePosixPath(data.decode())
        if target.is_absolute() or '..' in target.parts:
            raise ValueError('Symlink needs explicit review: ' + str(path))
        path.symlink_to(str(target))
    elif mode in ('100644', '100755'):
        path.write_bytes(data); path.chmod(0o755 if mode == '100755' else 0o644)
    else: raise ValueError('Unsupported file mode: ' + mode)


def asset_manifest(directory, config=None):
    directory = Path(directory)
    if not any((directory/n).exists() for n in (*vrm.FILES,vrm.PROVENANCE)): return {}
    vrm.verify_assets(directory,config)
    return {n:hashlib.sha256((directory/n).read_bytes()).hexdigest() for n in (*vrm.FILES,vrm.PROVENANCE)}


def prepared_manifest(directory):
    result={}
    mutable={'project.yml','VERSION.txt','ASFWDriver/Version/DriverVersion.hpp',METADATA,'.DS_Store'}
    for p in directory.rglob('*'):
        if not (p.is_file() or p.is_symlink()): continue
        rel=p.relative_to(directory).as_posix()
        if rel in mutable or any(part in ('build','ASFW.xcodeproj','__pycache__') for part in p.relative_to(directory).parts): continue
        if rel.startswith('Resources/VRM/') and p.name in (*vrm.FILES,vrm.PROVENANCE): continue
        result[rel]=dict(sha256=hashlib.sha256(read_file(p)).hexdigest(),mode='120000' if p.is_symlink() else ('100755' if p.stat().st_mode & stat.S_IXUSR else '100644'))
    return result


def composition(root=ROOT):
    lock = json.loads((root/'config/upstream.lock.json').read_text())
    layout = json.loads((root/'config/source-layout.json').read_text())
    fork = root/'vendor/asfirewire'
    actual = git(fork, 'rev-parse', 'HEAD').decode().strip()
    if actual != lock['commit']: raise ValueError('Submodule/lock commit mismatch')
    staged_link = subprocess.run(['git','-C',str(root),'ls-files','--stage','vendor/asfirewire'], capture_output=True, text=True, check=True).stdout
    if not staged_link or staged_link.split()[0] != '160000' or staged_link.split()[1] != actual:
        raise ValueError('Gitlink/lock commit mismatch')
    if git(fork, 'status', '--porcelain', '--untracked-files=no').strip():
        raise ValueError('Driver submodule has tracked modifications')
    digest = hashlib.sha256((root/'scripts/prepare.py').read_bytes())
    private_assets=asset_manifest(root/'build/private-vrm')
    digest.update(json.dumps(private_assets,sort_keys=True).encode())
    for p in ('config/upstream.lock.json', 'config/source-layout.json'):
        digest.update((root/p).read_bytes())
    for destination, record in sorted(layout['overlay'].items()):
        safe_path(destination); safe_path(record['path'])
        path = root/record['path']
        if not path.resolve().is_relative_to(root.resolve()): raise ValueError('Overlay escapes product root')
        data = read_file(path)
        if hashlib.sha256(data).hexdigest() != record['sha256']:
            raise ValueError('Overlay hash mismatch: '+record['path'])
        digest.update(destination.encode()+b'\0'+data)
    return fork, lock, layout, digest.hexdigest()


def ignored(path):
    return path in CLEANUP_FILES or path.startswith(CLEANUP_DIRS) or path == METADATA


def verify_parity(output, root=ROOT):
    expected = json.loads((root/'config/parity-tree.json').read_text())
    actual = {}
    private_assets=asset_manifest(output/'Resources/VRM')
    for p in output.rglob('*'):
        if not (p.is_file() or p.is_symlink()): continue
        rel = p.relative_to(output).as_posix()
        if ignored(rel) or (private_assets and rel.startswith('Resources/VRM/') and p.name in private_assets): continue
        data = read_file(p)
        mode = '120000' if p.is_symlink() else ('100755' if p.stat().st_mode & stat.S_IXUSR else '100644')
        actual[rel] = (mode, hashlib.sha1(b'blob '+str(len(data)).encode()+b'\0'+data).hexdigest())
    wanted = {p:(v['mode'],v['blob']) for p,v in expected['files'].items() if not ignored(p)}
    missing = sorted(wanted.keys()-actual.keys()); extra = sorted(actual.keys()-wanted.keys())
    changed = sorted(p for p in wanted.keys() & actual.keys() if wanted[p] != actual[p])
    if missing or extra or changed:
        raise ValueError(json.dumps(dict(missing=missing, extra=extra, changed=changed)))
    return dict(source_product_commit=expected['source_commit'], reference_tree=expected['tree'],
        verified_paths=len(wanted), content_modes_and_symlinks_match=True,
        product_changes=expected.get('product_changes', {}),
        cleanup_allowlist=dict(files=sorted(CLEANUP_FILES),directories=list(CLEANUP_DIRS)))


def prepare(output, *, root=ROOT, check=False, refresh=False):
    output = output.resolve(); root = root.resolve()
    if not output.is_relative_to(root) or output == root:
        raise ValueError('Output must be a dedicated directory inside the product checkout')
    if output != root/'driver-source' and not output.is_relative_to(root/'build'):
        raise ValueError('Output must be driver-source or inside build')
    fork, lock, layout, digest = composition(root)
    backup = None
    if output.exists():
        try: recorded = json.loads((output/METADATA).read_text())
        except (OSError,ValueError): recorded = {}
        if recorded.get('composition_digest') == digest:
            if recorded.get('prepared_manifest') != prepared_manifest(output):
                raise ValueError('Prepared source contents changed outside generated build metadata')
            if recorded.get('private_assets',{}) != asset_manifest(output/'Resources/VRM'):
                raise ValueError('Prepared private assets differ from source provenance')
            return dict(status='current',output=str(output),**recorded)
        if check or not refresh: raise ValueError('Prepared tree is stale or unrecorded; use --refresh to move it aside')
        backup=output.with_name(output.name+'.stale-'+uuid.uuid4().hex[:10])
        output.rename(backup)
    elif check: raise ValueError('No prepared source at '+str(output))
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(output.name+'.preparing-'+uuid.uuid4().hex[:10])
    temporary.mkdir()
    try:
        for path, record in entries(fork, lock['commit']).items():
            write_file(temporary/path, git(fork,'cat-file','blob',record['blob']), record['mode'])
        for prefix in layout['replace_roots']:
            safe_path(prefix)
            p = temporary/prefix.rstrip('/')
            if p.is_file() or p.is_symlink(): p.unlink()
            elif p.exists(): shutil.rmtree(p)
        for destination, record in layout['overlay'].items():
            write_file(temporary/destination, read_file(root/record['path']), record['mode'])
        parity = verify_parity(temporary, root)
        private_assets=asset_manifest(root/'build/private-vrm')
        if private_assets:
            for name in private_assets:
                target=temporary/'Resources/VRM'/name;target.parent.mkdir(parents=True,exist_ok=True)
                shutil.copyfile(root/'build/private-vrm'/name,target)
        metadata = dict(schema_version=2, private_assets=private_assets, prepared_manifest=prepared_manifest(temporary), fork_commit=lock['commit'], upstream_base=lock['upstream_base'],
            composition_digest=digest, source_product_commit=lock['source_product_commit'], parity=parity)
        (temporary/METADATA).write_text(json.dumps(metadata,indent=2)+'\n')
        temporary.rename(output)
    except BaseException:
        shutil.rmtree(temporary)
        if backup is not None and not output.exists(): backup.rename(output)
        raise
    return dict(status='prepared',output=str(output),**metadata)


def main(default_output='driver-source'):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--output',type=Path,default=ROOT/default_output)
    p.add_argument('--check',action='store_true');p.add_argument('--refresh',action='store_true')
    p.add_argument('--verify-parity',action='store_true')
    a=p.parse_args()
    try:
        result=prepare(a.output,check=a.check,refresh=a.refresh)
        if a.verify_parity: result['current_parity']=verify_parity(a.output)
    except (ValueError,subprocess.CalledProcessError) as e: p.exit(2,str(e)+'\n')
    result.pop("prepared_manifest",None)
    print(json.dumps(result,indent=2))

if __name__=='__main__': main()
