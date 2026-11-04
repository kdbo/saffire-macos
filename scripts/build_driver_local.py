#!/usr/bin/env python3
"""Build only the pinned driver locally, unsigned; never packages or installs."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
from prepare import ROOT, prepare
from release_version import release_info
from driver_compatibility import validate_driver

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--xcodegen',default=shutil.which('xcodegen'))
p.add_argument('--developer-dir',default='/Applications/Xcode.app/Contents/Developer')
a=p.parse_args()
if not a.xcodegen: p.error('Install XcodeGen or pass --xcodegen')
stage=ROOT/'driver-source';prepare(stage,check=True)
output=ROOT/'build/local-driver';output.mkdir(parents=True,exist_ok=True)
raw=subprocess.check_output([a.xcodegen,'dump','--spec',str(stage/'project.yml'),'--type','json'])
spec=json.loads(raw);spec['targets']={'ASFWDriver':spec['targets']['ASFWDriver']}
spec.pop('packages',None);spec.pop('schemes',None)
spec['targets']['ASFWDriver'].pop('preBuildScripts',None)
spec['targets']['ASFWDriver']['settings']['base']['CODE_SIGNING_ALLOWED']='NO'
config=output/'project.json';config.write_text(json.dumps(spec))
subprocess.run([a.xcodegen,'generate','--spec',str(config),'--project-root',str(stage),'--project',str(stage)],check=True)
env=dict(os.environ,DEVELOPER_DIR=a.developer_dir,ASFW_VERSION_OVERRIDE=release_info()['driver_version'])
subprocess.run(['bash',str(stage/'bump.sh'),'refresh'],env=env,check=True,cwd=stage)
log=output/'build.log'
with log.open('w') as stream:
 subprocess.run(['xcodebuild','-project',str(stage/'ASFW.xcodeproj'),'-target','ASFWDriver','-configuration','Release',
 '-sdk','driverkit','ONLY_ACTIVE_ARCH=NO','CODE_SIGNING_ALLOWED=NO','RUN_CLANG_STATIC_ANALYZER=NO',
 'COMPILER_INDEX_STORE_ENABLE=NO',f'SYMROOT={output}/products',f'OBJROOT={output}/objects',
 f'CLANG_MODULE_CACHE_PATH={output}/modules'],env=env,cwd=stage,stdout=stream,stderr=subprocess.STDOUT,check=True)
binary=output/'products/Release-driverkit/be.kdbo.saffire.driver.dext/be.kdbo.saffire.driver'
validate_driver(binary)
print('Unsigned local driver verified:',binary)
