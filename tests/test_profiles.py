import datetime
import sys
import unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from check_profiles import audit, permitted, pci_covers

class ProfileTests(unittest.TestCase):
    def test_pci_authorization_requires_profile_value_not_mask_coverage(self):
        key = 'com.apple.developer.driverkit.transport.pci'
        grant = [{'IOPCIPrimaryMatch':'0xFFFFFFFF&0x00000000'}]
        self.assertFalse(permitted(key, [{'IOPCIPrimaryMatch':'0x590111c1'}], grant))
        self.assertTrue(permitted(key, grant, grant))
        self.assertFalse(permitted(key, [], []))
    def test_pci_development_mask_covers_controller(self):
        self.assertTrue(pci_covers([{'IOPCIPrimaryMatch':'0xFFFFFFFF&0x00000000'}],[{'IOPCIPrimaryMatch':'0x590111c1'}]))
    def test_wrong_controller_rejected(self):
        self.assertFalse(pci_covers([{'IOPCIPrimaryMatch':'0x123411c1'}],[{'IOPCIPrimaryMatch':'0x590111c1'}]))
    def test_legacy_boolean_pci_rejected(self):
        self.assertFalse(pci_covers(True,[{'IOPCIPrimaryMatch':'0x590111c1'}]))
    def test_userclient_scoped(self):
        self.assertTrue(permitted('client',['be.kdbo.saffire.driver'],['be.kdbo.*']))
        self.assertFalse(permitted('client',['be.kdbo.saffire.driver'],['net.other.driver']))
    def test_false_not_equal_to_missing(self):
        self.assertFalse(permitted('permission',False,None))
    def test_expiry_team_identity_and_missing_grant(self):
        errors = audit({'ExpirationDate':datetime.datetime(2020,1,1)}, {'com.apple.developer.driverkit':True}, 'a', {'team_id':'T','signing_identity':'ABC'}, datetime.datetime(2026,1,1))
        self.assertTrue(any('expired' in x for x in errors))
        self.assertTrue(any('team' in x for x in errors))
        self.assertTrue(any('Missing' in x for x in errors))
        self.assertTrue(any('certificate' in x for x in errors))
if __name__ == '__main__': unittest.main()
