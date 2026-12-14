"""Extra registered devices cannot broaden an existing Bump delivery."""
import base64
import hashlib
import importlib.util
import os
from pathlib import Path
import plistlib
from types import SimpleNamespace
import unittest
from unittest import mock

SOURCE = Path(__file__).resolve().parents[1] / 'ci/bump-resign.py'
SPEC = importlib.util.spec_from_file_location('bump_device_scope', SOURCE)
SIGNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SIGNER)

class ExistingTargetTests(unittest.TestCase):
    def fixture(self, devices=None, content=b'existing-signed-profile', proof=None):
        udid='previous-target'
        items=[{'id':'TARGET','attributes':{'udid':udid,'platform':'IOS','status':'ENABLED'}},
               {'id':'UNRELATED','attributes':{'udid':'other-device','platform':'IOS','status':'ENABLED'}}] if devices is None else devices
        resource={'id':'EXISTING','attributes':{'profileType':'IOS_APP_ADHOC','profileState':'ACTIVE','profileContent':base64.b64encode(content).decode()}}
        api=SimpleNamespace(collection=mock.Mock(side_effect=lambda path,query=None:[resource] if path=='/v1/profiles' else items),request=mock.Mock())
        def readiness(scoped,der):
            selected=scoped.collection('/v1/devices',{'filter[platform]':'IOS','filter[status]':'ENABLED'})
            if len(selected)!=1 or selected[0]['attributes'].get('status')!='ENABLED':raise RuntimeError('Expected exactly the one registered enabled iOS device')
            return {'id':'CERT'},selected[0]
        module=SimpleNamespace(signing_readiness=mock.Mock(side_effect=readiness),helper=SimpleNamespace(decode_base64=base64.b64decode),
            run=mock.Mock(return_value=plistlib.dumps({'ProvisionedDevices':[udid]})),
            probe_profile_compatibility=mock.Mock(return_value=proof or {'application_identifier_kind':'wildcard','compatible_scoped_identifiers':[SIGNER.ROOT_ID+s for s in SIGNER.SUFFIXES]}))
        return module,api,resource

    def call(self,module,api):
        with mock.patch.object(SIGNER,'EXISTING_BUMP_PROFILE_SHA256',hashlib.sha256(b'existing-signed-profile').hexdigest()),mock.patch.dict(os.environ,{'APPLE_TEAM_ID':'TEAMTEST00'}):
            return SIGNER.existing_bump_signing_readiness(module,SIGNER.ReadOnlyAPI(api),b'cert')

    def test_multiple_devices_select_only_previous_profile_target_without_writes(self):
        module,api,_=self.fixture();cert,device=self.call(module,api)
        self.assertEqual(device['id'],'TARGET');self.assertEqual(cert['id'],'CERT');api.request.assert_not_called()
        module.probe_profile_compatibility.assert_called_once()

    def test_foreign_profile_cannot_select_a_device(self):
        module,api,_=self.fixture(content=b'other-profile')
        with self.assertRaisesRegex(SIGNER.BumpError,'previous_bump_profile_not_unique_or_missing'):self.call(module,api)
        module.run.assert_not_called();api.request.assert_not_called()

    def test_profile_with_incomplete_namespace_or_wrong_key_is_rejected(self):
        for proof in ({'application_identifier_kind':'explicit','compatible_scoped_identifiers':[]},{'application_identifier_kind':'wildcard','compatible_scoped_identifiers':[SIGNER.ROOT_ID]}):
            module,api,_=self.fixture(proof=proof)
            with self.subTest(proof=proof),self.assertRaisesRegex(SIGNER.BumpError,'previous_bump_profile_scope_invalid'):self.call(module,api)
        module,api,_=self.fixture();module.probe_profile_compatibility.side_effect=RuntimeError('Profile certificate/expiry mismatch')
        with self.assertRaisesRegex(RuntimeError,'certificate/expiry'):self.call(module,api)

    def test_missing_or_disabled_previous_device_is_not_replaced(self):
        for items in ([{'id':'A','attributes':{'udid':'a','status':'ENABLED'}},{'id':'B','attributes':{'udid':'b','status':'ENABLED'}}],
                      [{'id':'A','attributes':{'udid':'previous-target','status':'DISABLED'}},{'id':'B','attributes':{'udid':'b','status':'ENABLED'}}]):
            module,api,_=self.fixture(devices=items)
            with self.subTest(items=items),self.assertRaisesRegex(RuntimeError,'Expected exactly'):self.call(module,api)
            api.request.assert_not_called()

    def test_invalid_certificate_failure_does_not_trigger_fallback(self):
        module,api,_=self.fixture();module.signing_readiness.side_effect=RuntimeError('Existing Apple distribution certificate is not valid')
        with self.assertRaisesRegex(RuntimeError,'certificate is not valid'):self.call(module,api)
        api.collection.assert_not_called()

    def test_read_only_device_scope_forbids_mutations(self):
        api=SimpleNamespace(request=mock.Mock());scoped=SIGNER.ExistingBumpDeviceAPI(api,'target')
        for method in ('POST','PATCH','DELETE'):
            with self.subTest(method=method),self.assertRaises(SIGNER.BumpError):scoped.request(method,'/v1/devices',{})
        api.request.assert_not_called()
