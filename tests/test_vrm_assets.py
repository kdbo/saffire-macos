import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import stage_vrm_assets as assets
import prepare
import package_control_panel
import package_dmg

class PrivateVRMAssetsTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.engine=self.root/'engine';(self.engine/'assets').mkdir(parents=True)
        self.data={'vrm.dat':b'synthetic coefficient fixture','vrm.xml':b'<synthetic metadata="fixture"/>'}
        for name,data in self.data.items():(self.engine/'assets'/name).write_bytes(data)
        subprocess.run(['git','init','-q',str(self.engine)],check=True)
        self.git('add','assets')
        self.git('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','-qm','Fixture')
        self.config={'repository':'kdbo/vrm-engine','revision':self.git('rev-parse','HEAD').strip(),
                     'sha256':{name:hashlib.sha256(data).hexdigest() for name,data in self.data.items()}}
        self.output=self.root/'resources/VRM'
    def git(self,*args):
        return subprocess.check_output(['git','-C',str(self.engine),*args],text=True)
    def test_clean_pinned_pair_and_bundle_provenance(self):
        manifest=assets.stage(self.engine,self.output,self.config,require_clean=True)
        self.assertFalse(manifest['source_assets_uncommitted'])
        self.assertEqual(assets.verify_assets(self.output,self.config),manifest)
        self.assertEqual({n:(self.output/n).read_bytes() for n in self.data},self.data)
    def test_missing_or_bad_pair_never_partially_stages(self):
        for case in ('bad','missing'):
            path=self.engine/'assets/vrm.xml'
            if case=='bad':path.write_bytes(b'bad')
            else:path.unlink()
            with self.assertRaises((ValueError,OSError)):assets.stage(self.engine,self.output,self.config)
            self.assertFalse(self.output.exists())
    def test_wrong_revision_stops_before_output(self):
        config=copy.deepcopy(self.config);config['revision']='a'*40
        with self.assertRaisesRegex(ValueError,'checkout differs'):assets.stage(self.engine,self.output,config)
        self.assertFalse(self.output.exists())
    def test_clean_requirement_rejects_uncommitted_matching_assets(self):
        data=b'locally modified metadata';(self.engine/'assets/vrm.xml').write_bytes(data)
        self.config['sha256']['vrm.xml']=hashlib.sha256(data).hexdigest()
        with self.assertRaisesRegex(ValueError,'committed, clean'):assets.stage(self.engine,self.output,self.config,True)
        self.assertFalse(self.output.exists())
    def test_different_existing_destination_is_preserved(self):
        self.output.mkdir(parents=True);(self.output/'vrm.xml').write_bytes(b'local changes')
        with self.assertRaisesRegex(ValueError,'Preserving'):assets.stage(self.engine,self.output,self.config)
        self.assertFalse((self.output/'vrm.dat').exists())
        self.assertEqual((self.output/'vrm.xml').read_bytes(),b'local changes')
    def test_app_verification_detects_missing_changed_and_dirty_resources(self):
        app=self.root/'App.app';directory=app/'Contents/Resources/VRM'
        assets.stage(self.engine,directory,self.config,True)
        with mock.patch.object(assets,'load_config',return_value=self.config):
            assets.verify_bundle(app)
            (directory/'vrm.dat').write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError,'hash'):assets.verify_bundle(app)
            (directory/'vrm.dat').write_bytes(self.data['vrm.dat'])
            meta=json.loads((directory/assets.PROVENANCE).read_text());meta['source_assets_uncommitted']=True
            (directory/assets.PROVENANCE).write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError,'provenance'):assets.verify_bundle(app)
            (directory/'vrm.xml').unlink()
            with self.assertRaises(OSError):assets.verify_bundle(app)
    def test_changed_prepared_assets_participate_in_freshness_check(self):
        output=self.root/'private-vrm'
        assets.stage(self.engine,output,self.config,True)
        manifest=prepare.asset_manifest(output,self.config)
        self.assertEqual(set(manifest),set((*assets.FILES,assets.PROVENANCE)))
        (output/'vrm.xml').write_bytes(b'corrupt')
        with self.assertRaisesRegex(ValueError,'hash'):prepare.asset_manifest(output,self.config)
    def test_vendor_files_cannot_be_tracked_in_public_product_tree(self):
        with mock.patch.object(assets,'ROOT',self.engine):
            with self.assertRaisesRegex(ValueError,'must not be tracked'):assets.check_public_source()
    def test_config_refuses_branch_or_other_asset_repository(self):
        for key,value in [('revision','main'),('repository','someone/other')]:
            config=copy.deepcopy(self.config);config[key]=value;path=self.root/'config.json';path.write_text(json.dumps(config))
            with self.assertRaises(ValueError):assets.load_config(path)
    def test_standalone_packaging_requires_resources_before_signing(self):
        with mock.patch.object(sys,'argv',['package','--app','missing.app','--build','1','--ui-preview']),mock.patch.object(package_control_panel,'release_info',return_value={'build':1,'marketing_version':'0.1.0'}),mock.patch.object(package_control_panel,'validate_app',return_value={'CFBundleShortVersionString':'0.1.0'}),mock.patch.object(package_control_panel,'verify_bundle',side_effect=ValueError('Missing VRM')),mock.patch.object(package_control_panel.subprocess,'run') as run:
            with self.assertRaisesRegex(ValueError,'Missing VRM'):package_control_panel.main()
            run.assert_not_called()
    def test_combined_packaging_requires_resources_before_signing(self):
        with mock.patch.object(sys,'argv',['package','--installer','missing-installer.app','--panel','missing-panel.app','--build','1','--ui-preview']),mock.patch.object(package_dmg,'release_info',return_value={'build':1}),mock.patch.object(package_dmg,'validate_bundles'),mock.patch.object(package_dmg,'verify_bundle',side_effect=ValueError('Missing VRM')),mock.patch.object(package_dmg,'run') as run:
            with self.assertRaisesRegex(ValueError,'Missing VRM'):package_dmg.main()
            run.assert_not_called()

if __name__=='__main__':unittest.main()
