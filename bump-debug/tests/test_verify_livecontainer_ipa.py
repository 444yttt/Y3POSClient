import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock
import zipfile

from test_package_ipa import pack, macho, entitlement_macho

spec = importlib.util.spec_from_file_location("verify_lc", Path(__file__).resolve().parents[1] / "scripts/verify_livecontainer_ipa.py")
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)


class ProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source, self.output, self.library = [self.root / name for name in ("original.ipa", "guest.ipa", "debug.dylib")]
        self.library.write_bytes(macho(library=True))
        with zipfile.ZipFile(self.source, "w") as z:
            z.writestr(verify.ROOT + "Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "co.amo.ios.location", "CFBundleExecutable": "Location",
                "CFBundleShortVersionString": "2.135.0", "CFBundleVersion": "261126153935",
                "KEYCHAIN_SHARED_GROUP": "77MC4P97AV.co.amo.shared-group"}))
            z.writestr(verify.ROOT + "Location", entitlement_macho())
            z.writestr(verify.ROOT + "asset.dat", b"original asset")
        digest = pack.sha256_file(self.source)
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(verify, "PINNED_SHA256", digest).start()
        pack._package_ipa(self.source, self.library, self.output, contract=pack._InputContract(digest), mode="livecontainer")

    def sidestore(self):
        pack._package_ipa(self.source, self.library, self.output, contract=pack._InputContract(pack.sha256_file(self.source)), mode="sidestore", team_id="2CLB9J3SQB")

    def test_sidestore_accepts_preserved_entitlements_and_matching_keychain_config(self):
        self.sidestore()
        receipt = verify.verify(self.source, self.output, self.library, mode="sidestore", team_id="2CLB9J3SQB")
        self.assertTrue(receipt["entitlements"]["original_shared_keychain_declaration_preserved"])
        self.assertEqual(receipt["keychain_configuration_files"], [verify.ROOT + "Info.plist"])

    def test_sidestore_rejects_wrong_team_and_unrelated_plist_edits(self):
        self.sidestore()
        with self.assertRaisesRegex(ValueError, "configuration edit"):
            verify.verify(self.source, self.output, self.library, mode="sidestore", team_id="ABCDE12345")
        def alter(data):
            info=plistlib.loads(data); info["CFBundleIdentifier"]="unrelated.app"; return plistlib.dumps(info)
        self.rewrite(verify.ROOT + "Info.plist", alter)
        with self.assertRaisesRegex(ValueError, "configuration edit"):
            verify.verify(self.source, self.output, self.library, mode="sidestore", team_id="2CLB9J3SQB")

    def test_sidestore_rejects_missing_entitlement_command(self):
        with self.assertRaisesRegex(ValueError, "load-command edits"):
            verify.verify(self.source, self.output, self.library, mode="sidestore", team_id="2CLB9J3SQB")

    def rewrite(self, name, change):
        with zipfile.ZipFile(self.output) as z:
            entries = [(i, z.read(i)) for i in z.infolist()]
        with zipfile.ZipFile(self.output, "w") as z:
            for i, data in entries:
                z.writestr(i, change(data) if i.filename == name else data)

    def test_accepts_preserved_guest_with_only_loader_and_library_changes(self):
        receipt = verify.verify(self.source, self.output, self.library)
        self.assertTrue(receipt["verified"])
        self.assertEqual(receipt["unchanged_info_plists"], 1)

    def test_rejects_native_instruction_patch(self):
        def corrupt(data):
            data = bytearray(data); data[512] ^= 1; return bytes(data)
        self.rewrite(verify.ROOT + "Location", corrupt)
        with self.assertRaisesRegex(ValueError, "payload changed"):
            verify.verify(self.source, self.output, self.library)

    def test_rejects_rewritten_bundle_configuration_and_assets(self):
        for name in (verify.ROOT + "Info.plist", verify.ROOT + "asset.dat"):
            with self.subTest(name=name):
                self.rewrite(name, lambda data: data + b" ")
                with self.assertRaisesRegex(ValueError, "content changed"):
                    verify.verify(self.source, self.output, self.library)
                self.rewrite(name, lambda data: data[:-1])

    def test_rejects_added_files(self):
        with zipfile.ZipFile(self.output, "a") as z:
            z.writestr(verify.ROOT + "extra", b"unexpected")
        with self.assertRaisesRegex(ValueError, "added or missing"):
            verify.verify(self.source, self.output, self.library)

    def test_rejects_unexpected_library_code(self):
        self.rewrite(verify.LIBRARY, lambda data: data[:512] + b"x" + data[513:])
        with self.assertRaisesRegex(ValueError, "payload changed"):
            verify.verify(self.source, self.output, self.library)

    def test_rejects_unpinned_source(self):
        self.source.write_bytes(self.source.read_bytes() + b"changed")
        with self.assertRaisesRegex(ValueError, "not the pinned input"):
            verify.verify(self.source, self.output, self.library)


if __name__ == "__main__":
    unittest.main()
