"""Exercise real pinned Git input, stale output preservation and source checks."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import prepare

class CompositionTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)/'product';self.root.mkdir()
        self.fork=self.root/'vendor/asfirewire';self.fork.mkdir(parents=True)
        self.git(self.fork,'init','-q');self.git(self.root,'init','-q')
        for name,data in {'ASFWDriver/engine.cpp':b'driver-v1','ASFW/main.swift':b'upstream-app','project.yml':b'upstream-build'}.items():
            p=self.fork/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data)
        self.git(self.fork,'add','-A');self.git(self.fork,'-c','user.name=Fixture','-c','user.email=test@example.invalid','commit','-qm','Driver fixture')
        self.commit=self.git(self.fork,'rev-parse','HEAD').strip()
        self.git(self.root,'add','vendor/asfirewire')
        (self.root/'scripts').mkdir();shutil.copyfile(prepare.__file__,self.root/'scripts/prepare.py')
        (self.root/'config').mkdir();(self.root/'Apps').mkdir()
        (self.root/'Apps/main.swift').write_bytes(b'product-app')
        (self.root/'Apps/project.yml').write_bytes(b'product-build')
        self.layout={'replace_roots':['ASFW/','project.yml'],'overlay':{}}
        for dest,src in [('ASFW/main.swift','Apps/main.swift'),('project.yml','Apps/project.yml')]:
            self.layout['overlay'][dest]={'path':src,'mode':'100644','sha256':hashlib.sha256((self.root/src).read_bytes()).hexdigest()}
        self.write('source-layout.json',self.layout)
        self.write('upstream.lock.json',{'commit':self.commit,'upstream_base':self.commit,'source_product_commit':'a'*40})
        self.baseline={'source_commit':'a'*40,'tree':'b'*40,'files':{}}
        for path,data in {'ASFWDriver/engine.cpp':b'driver-v1','ASFW/main.swift':b'product-app','project.yml':b'product-build'}.items():
            blob=self.git(self.fork,'hash-object','--stdin',data=data).strip()
            self.baseline['files'][path]={'type':'blob','mode':'100644','blob':blob}
        self.write('parity-tree.json',self.baseline)
        self.output=self.root/'driver-source'
    def git(self,root,*args,data=None):
        return subprocess.check_output(['git','-C',str(root),*args],input=data,stderr=subprocess.DEVNULL).decode()
    def write(self,name,data): (self.root/'config'/name).write_text(json.dumps(data))
    def compose(self,**kwargs):return prepare.prepare(self.output,root=self.root,**kwargs)
    def test_reconstructs_product_overlay_and_driver_without_editing_sources(self):
        self.compose();self.assertEqual((self.output/'ASFW/main.swift').read_bytes(),b'product-app')
        self.assertEqual((self.fork/'ASFW/main.swift').read_bytes(),b'upstream-app')
        self.assertEqual(prepare.verify_parity(self.output,self.root)['verified_paths'],3)
        self.assertEqual(self.compose(check=True)['status'],'current')
    def test_submodule_lock_mismatch_stops_before_writing(self):
        self.write('upstream.lock.json',{'commit':'f'*40,'upstream_base':self.commit})
        with self.assertRaisesRegex(ValueError,'Submodule/lock'):self.compose()
        self.assertFalse(self.output.exists())
    def test_dirty_driver_is_not_silently_ignored(self):
        (self.fork/'ASFWDriver/engine.cpp').write_bytes(b'local work')
        with self.assertRaisesRegex(ValueError,'tracked modifications'):self.compose()
        self.assertEqual((self.fork/'ASFWDriver/engine.cpp').read_bytes(),b'local work')
    def test_changed_overlay_and_prepared_code_are_detected(self):
        self.compose();(self.output/'ASFWDriver/engine.cpp').write_bytes(b'corrupt')
        with self.assertRaisesRegex(ValueError,'Prepared source contents changed'):self.compose(check=True)
        self.assertEqual((self.output/'ASFWDriver/engine.cpp').read_bytes(),b'corrupt')
        (self.root/'Apps/main.swift').write_bytes(b'edited')
        with self.assertRaisesRegex(ValueError,'Overlay hash mismatch'):self.compose(check=True)
    def test_failed_refresh_restores_original_output(self):
        self.compose()
        (self.root/'Apps/main.swift').write_bytes(b'changed')
        self.layout['overlay']['ASFW/main.swift']['sha256']=hashlib.sha256(b'changed').hexdigest()
        self.write('source-layout.json',self.layout)
        with self.assertRaisesRegex(ValueError,'changed'):self.compose(refresh=True)
        self.assertEqual((self.output/'ASFW/main.swift').read_bytes(),b'product-app')
    def test_unsafe_output_and_overlay_never_overwrite_product(self):
        with self.assertRaisesRegex(ValueError,'dedicated directory'):prepare.prepare(self.root,root=self.root)
        self.layout['overlay']['../outside.cpp']=self.layout['overlay'].pop('ASFW/main.swift')
        self.write('source-layout.json',self.layout)
        with self.assertRaisesRegex(ValueError,'Unsafe source path'):self.compose()
        self.assertFalse(self.output.exists())

if __name__=='__main__':unittest.main()
